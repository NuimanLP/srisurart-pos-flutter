import { createHash, randomUUID } from 'node:crypto';
import type { INestApplication } from '@nestjs/common';
import request from 'supertest';
import type { DataSource } from 'typeorm';
import type { Redis } from 'ioredis';
import {
  accessToken,
  createTestApp,
  resetTenant,
  seedOpenShift,
  seedProduct,
} from './support/fixture.js';

const TENANT = '7f000000-0000-4000-8000-00000000000f';
const DEVICE_TOKEN = 'refused-input-device-token';
const NUL = '\u0000';

/** Values that pass the parsers and that Postgres refuses, and the till's queue behind them. */
describe('input Postgres refuses', () => {
  let app: INestApplication;
  let admin: DataSource;
  let cache: Redis;
  let token: string;
  let productId: string;

  beforeAll(async () => {
    ({ app, admin, cache } = await createTestApp());
  });

  beforeEach(async () => {
    const fixture = await resetTenant(admin, TENANT, { cache });
    await admin.query(
      `UPDATE devices SET token_hash = $1 WHERE tenant_id = $2::uuid AND id = $3`,
      [createHash('sha256').update(DEVICE_TOKEN).digest('hex'), TENANT, fixture.posDeviceId],
    );
    productId = randomUUID();
    await seedProduct(admin, TENANT, {
      id: productId, partNo: 'N1', name: 'n', price: 100, cost: 50, stock: 10,
    });
    await seedOpenShift(admin, TENANT, fixture.posDeviceId);
    token = accessToken({
      tenantId: TENANT, userId: fixture.userId, role: 'owner',
      deviceId: fixture.posDeviceId, deviceRole: 'pos',
    });
  });

  afterAll(async () => {
    await resetTenant(admin, TENANT, { cache });
    await admin.query(`DELETE FROM tenants WHERE id = $1::uuid`, [TENANT]);
    await app.close();
  });

  const send = (method: 'get' | 'post' | 'patch', path: string, body?: object) => {
    const req = request(app.getHttpServer())[method](`/api/v1${path}`)
      .set('Authorization', `Bearer ${token}`)
      .set('Idempotency-Key', randomUUID());
    return body ? req.send(body) : req;
  };
  const push = (ops: object[]) =>
    request(app.getHttpServer()).post('/api/v1/sync/push')
      .set('X-Device-Token', DEVICE_TOKEN)
      .send({ outboxRemaining: 0, ops })
      .expect(200)
      .then((r) => r.body.data.results as Array<Record<string, any>>);
  const customerOp = (name: string) => ({
    opId: randomUUID(), idempotencyKey: randomUUID(), type: 'customer.create',
    payload: { id: randomUUID(), name },
  });
  const saleBody = () => ({
    id: randomUUID(), subtotal: '100.00', discount: '0.00', total: '100.00',
    paymentMethod: 'เงินสด', customerName: `สม${NUL}ชาย`,
    items: [{ lineNo: 1, productId, partNo: 'N1', name: `ผ้า${NUL}เบรก`, qty: 1, price: '100.00' }],
  });
  const customerNames = async () =>
    (await admin.query(`SELECT name FROM customers WHERE tenant_id = $1::uuid ORDER BY name`, [TENANT]))
      .map((r: { name: string }) => r.name);

  /** Makes the insert of any customer named `bad` fail with `sqlState`, until the returned undo. */
  const breakCustomer = async (body: string) => {
    await admin.query(`CREATE OR REPLACE FUNCTION test_refuse() RETURNS trigger LANGUAGE plpgsql AS
      $f$ BEGIN IF NEW.tenant_id = '${TENANT}' AND NEW.name = 'bad' THEN ${body} END IF; RETURN NEW; END $f$`);
    await admin.query(`CREATE OR REPLACE TRIGGER test_refuse BEFORE INSERT ON customers FOR EACH ROW EXECUTE FUNCTION test_refuse()`);
    return async () => {
      await admin.query(`DROP TRIGGER test_refuse ON customers`);
      await admin.query(`DROP FUNCTION test_refuse()`);
    };
  };
  const raise = (state: string) => `RAISE EXCEPTION 'test' USING ERRCODE = '${state}';`;

  it.each([
    ['get', `/products?search=${encodeURIComponent(NUL)}`, undefined],
    ['get', '/sales?from=-000001-01-01', undefined],
    ['get', '/quotes?from=%2B275760-09-13T00%3A00%3A00Z', undefined],
    ['post', '/customers', { name: `a${NUL}b` }],
    ['post', '/shifts/current/entries', { type: 'in', amount: '1.00', note: NUL + 'x' }],
    ['patch', '/settings', { quoteValidDays: 99_999_999_999 }],
    ['patch', '/settings', { quoteValidDays: 1e308 }],
    ['post', '/sync/discards', { opId: randomUUID(), type: 'customer.create', note: 'half an emoji \ud83d' }],
  ] as const)('%s %s answers 400 in the usual shape, not 500', async (method, path, body) => {
    const res = await send(method, path, body);
    expect({ status: res.status, body: res.body }).toEqual({
      status: 400,
      body: { status: 'error', error: { code: 'BAD_REQUEST', message: expect.any(String) } },
    });
  });

  it('a NUL in a name does not cost the shop its sale, online or from the queue', async () => {
    const online = saleBody();
    expect((await send('post', '/sales', online)).status).toBe(201);
    const queued = saleBody();
    const results = await push([
      customerOp(`สม${NUL}ศรี`),
      { opId: randomUUID(), idempotencyKey: randomUUID(), type: 'sale.create', payload: queued },
    ]);
    expect(results.map((r) => r.status)).toEqual(['applied', 'applied']);
    const rows = await admin.query(
      `SELECT s.customer_name, i.name FROM sales s JOIN sale_items i ON i.tenant_id = s.tenant_id AND i.sale_id = s.id
        WHERE s.tenant_id = $1::uuid`, [TENANT]);
    expect(rows).toEqual(Array(2).fill({ customer_name: 'สมชาย', name: 'ผ้าเบรก' }));
    expect(await customerNames()).toEqual(['สมศรี']);
  });

  it.each(['22003', '22P02', '23502', '23503', '23514'])(
    'a queued op refused with %s is final and the ops behind it go on',
    async (state) => {
      const undo = await breakCustomer(raise(state));
      try {
        const results = await push([customerOp('bad'), customerOp('good')]);
        expect(results.map((r) => r.status)).toEqual(['rejected', 'applied']);
        expect(results[0]).toMatchObject({ code: 'BAD_REQUEST', message: expect.stringMatching(/[ก-๙]/) });
      } finally {
        await undo();
      }
      expect(await customerNames()).toEqual(['good']);
    },
  );

  it.each([
    ['a deadlock', raise('40P01')],
    ['a serialization failure', raise('40001')],
    ['a statement timeout', raise('57014')],
    ['a lock timeout', raise('55P03')],
    ['a full disk', raise('53100')],
    ['two writers racing for one key', raise('23505')],
    ['a lost connection', 'PERFORM pg_terminate_backend(pg_backend_pid());'],
  ])('%s stays `retry`: the op is applied when it is sent again', async (_, fault) => {
    const ops = [customerOp('bad'), customerOp('good')];
    const undo = await breakCustomer(fault);
    try {
      expect((await push(ops)).map((r) => r.status)).toEqual(['retry', 'retry']);
      expect(await customerNames()).toEqual([]);
    } finally {
      await undo();
    }
    expect((await push(ops)).map((r) => r.status)).toEqual(['applied', 'applied']);
    expect(await customerNames()).toEqual(['bad', 'good']);
  });
});
