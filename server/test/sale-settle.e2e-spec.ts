import { createHash } from 'node:crypto';
import type { INestApplication } from '@nestjs/common';
import request, { type Response } from 'supertest';
import type { DataSource } from 'typeorm';
import {
  accessToken,
  createTestApp,
  resetTenant,
  seedOpenShift,
  seedProduct,
  type TenantFixture,
} from './support/fixture.js';
import { testId } from './support/test-ids.js';

// `POST /sales/:id/settle`: what became of a bill whose answer was lost. The till acts on the
// answer at once — "not recorded" means the same goods are sold again — so what is under test
// is that the answer stays true, whatever the lost request still does. Real Postgres: the
// primary key of `idempotency_keys` is the mechanism.
const TENANT = '5e771e00-5555-4555-8555-5e771e000001';
const DEVICE_TOKEN = 'settle-e2e-pos-device';

describe('POST /sales/:id/settle (e2e)', () => {
  let app: INestApplication;
  let admin: DataSource;
  let cache: import('ioredis').Redis;
  let fixture: TenantFixture;
  let posToken: string;
  let seq = 0;

  const send = (path: string, key: string, body?: object, token = posToken) => {
    const req = request(app.getHttpServer())
      .post(`/api/v1${path}`)
      .set('Authorization', `Bearer ${token}`)
      .set('Idempotency-Key', key);
    // `.then`: supertest sends nothing before it is awaited.
    return (body ? req.send(body) : req).then((r) => r);
  };

  /** A bill of one filter, as the till sends it, and the key it goes out under. */
  const bill = (over: Record<string, unknown> = {}) => {
    const name = `settle-${++seq}-${Date.now()}`;
    return {
      key: `k-${name}`,
      body: {
        id: testId(name),
        subtotal: '85.00',
        discount: '0.00',
        total: '85.00',
        paymentMethod: 'เงินสด',
        items: [
          { lineNo: 1, productId: testId('p1'), name: 'Oil Filter', qty: 1, price: '85.00' },
        ],
        ...over,
      },
    };
  };
  type Bill = ReturnType<typeof bill>;

  const sell = (b: Bill) => send('/sales', b.key, b.body);
  const settle = (b: Bill) => send(`/sales/${b.body.id}/settle`, b.key);
  const push = (b: Bill, over: Record<string, unknown> = {}) =>
    request(app.getHttpServer())
      .post('/api/v1/sync/push')
      .set('X-Device-Token', DEVICE_TOKEN)
      .send({
        outboxRemaining: 0,
        ops: [
          {
            opId: testId(`op-${b.key}`),
            idempotencyKey: b.key,
            type: 'sale.create',
            payload: { ...b.body, date: new Date().toISOString(), ...over },
          },
        ],
      })
      .then((r) => r.body.data.results[0]);

  const refusedKey = (res: Response) => {
    expect(res.status).toBe(409);
    expect(res.body.error.code).toBe('IDEMPOTENCY_KEY_REUSED');
  };
  const notRecorded = (res: Response) => {
    expect(res.status).toBe(200);
    expect(res.body.data).toEqual({ recorded: false });
  };
  const recorded = (res: Response, b: Bill, receiptNo: string) => {
    expect(res.status).toBe(200);
    expect(res.body.data).toMatchObject({
      recorded: true,
      sale: { id: b.body.id, receiptNo, total: '85.00', voided: false },
    });
    expect(res.body.data.sale.items).toHaveLength(1);
  };

  /** Bills in the books, and filters left of 40: the two must always agree. */
  const books = async () => {
    const [row] = (await admin.query(
      `SELECT (SELECT count(*)::int FROM sales WHERE tenant_id = $1::uuid) AS bills,
              (SELECT stock FROM products WHERE tenant_id = $1::uuid AND id = $2) AS stock`,
      [TENANT, testId('p1')],
    )) as { bills: number; stock: number }[];
    expect(row.stock).toBe(40 - row.bills);
    return row.bills;
  };

  /**
   * Runs `race` while the drawer row is held, which stops a bill in the middle of its
   * transaction: its key is claimed, nothing is committed. `release` lets it go on;
   * `closing` the drawer first makes it fail.
   */
  const whileHeld = async (
    race: (release: (opts?: { closing: boolean }) => Promise<void>) => Promise<void>,
  ) => {
    const holder = admin.createQueryRunner();
    await holder.connect();
    await holder.startTransaction();
    try {
      await holder.query(
        `SELECT id FROM shifts WHERE tenant_id = $1::uuid AND is_active FOR UPDATE`,
        [TENANT],
      );
      await race(async (opts) => {
        if (opts?.closing) {
          await holder.query(
            `UPDATE shifts SET closed_at = now(), physical_cash = 0
              WHERE tenant_id = $1::uuid AND is_active`,
            [TENANT],
          );
        }
        await holder.commitTransaction();
      });
    } finally {
      if (holder.isTransactionActive) await holder.rollbackTransaction();
      await holder.release();
    }
  };

  /** Until `n` statements like `sql` wait for a lock: sent is not the same as arrived. */
  const blocked = async (sql: string, n = 1) => {
    const deadline = Date.now() + 4_000;
    for (;;) {
      const [row] = (await admin.query(
        `SELECT count(*)::int AS n FROM pg_stat_activity
          WHERE usename = 'pos_app' AND datname = current_database()
            AND wait_event_type = 'Lock' AND query ILIKE $1`,
        [sql],
      )) as { n: number }[];
      if (row.n === n) return;
      if (Date.now() > deadline) throw new Error(`${row.n} of ${n} waiting: ${sql}`);
      await new Promise((r) => setTimeout(r, 20));
    }
  };
  const ON_DRAWER = '%FROM shifts%FOR SHARE%';
  const ON_KEY = '%INSERT INTO idempotency_keys%';

  beforeAll(async () => {
    ({ app, admin, cache } = await createTestApp());
  });

  beforeEach(async () => {
    fixture = await resetTenant(admin, TENANT, { posDeviceNo: 6, cache });
    await admin.query(
      `UPDATE devices SET token_hash = $1 WHERE tenant_id = $2::uuid AND id = $3`,
      [createHash('sha256').update(DEVICE_TOKEN).digest('hex'), TENANT, fixture.posDeviceId],
    );
    posToken = accessToken({
      tenantId: TENANT,
      userId: fixture.userId,
      role: 'owner',
      deviceId: fixture.posDeviceId,
      deviceRole: 'pos',
    });
    await seedProduct(admin, TENANT, {
      id: testId('p1'),
      partNo: 'OF-1',
      name: 'Oil Filter',
      price: 85,
      cost: 50,
      stock: 40,
    });
    await seedOpenShift(admin, TENANT, fixture.posDeviceId, { userId: fixture.userId });
  });

  afterAll(async () => {
    await resetTenant(admin, TENANT);
    await admin.query(`DELETE FROM tenants WHERE id = $1::uuid`, [TENANT]);
    await app.close();
  });

  describe('against the lost request', () => {
    it('it was recorded: the bill, and again on a second asking', async () => {
      const b = bill();
      const receiptNo = (await sell(b)).body.data.receiptNo;
      recorded(await settle(b), b, receiptNo);
      recorded(await settle(b), b, receiptNo);
      expect(await books()).toBe(1);
    });

    it('it arrives after the answer "not recorded": refused, however often', async () => {
      const b = bill();
      notRecorded(await settle(b));
      refusedKey(await sell(b));
      notRecorded(await settle(b)); // this one puts the answer in Redis
      refusedKey(await sell(b));
      expect(await books()).toBe(0);
      // The same goods as a new bill are one sale.
      expect((await sell(bill())).status).toBe(201);
      expect(await books()).toBe(1);
    });

    it('it is still being written: no answer, then the bill', async () => {
      const b = bill();
      await whileHeld(async (release) => {
        const lost = sell(b);
        await blocked(ON_DRAWER);
        const asked = await settle(b); // gives up after CLAIM_LOCK_TIMEOUT
        expect(asked.status).toBe(503);
        expect(asked.body.error.code).toBe('IDEMPOTENCY_KEY_IN_FLIGHT');
        await release();
        const sold = await lost;
        expect(sold.status).toBe(201);
        recorded(await settle(b), b, sold.body.data.receiptNo);
      });
      expect(await books()).toBe(1);
    });

    it('it commits while the question waits: the bill', async () => {
      const b = bill();
      await whileHeld(async (release) => {
        const lost = sell(b);
        await blocked(ON_DRAWER);
        const asked = [settle(b), settle(b)];
        await blocked(ON_KEY, 2);
        await release();
        const receiptNo = (await lost).body.data.receiptNo;
        for (const a of asked) recorded(await a, b, receiptNo);
      });
      expect(await books()).toBe(1);
    });

    it('it fails while the question waits: not recorded, and it stays so', async () => {
      const b = bill();
      await whileHeld(async (release) => {
        const lost = sell(b);
        await blocked(ON_DRAWER);
        const asked = settle(b);
        await blocked(ON_KEY);
        await release({ closing: true });
        expect((await lost).body.error.code).toBe('NO_OPEN_SHIFT');
        notRecorded(await asked);
      });
      // The drawer is open again, so only the key can refuse it.
      await admin.query(
        `UPDATE shifts SET closed_at = NULL, physical_cash = NULL WHERE tenant_id = $1::uuid`,
        [TENANT],
      );
      refusedKey(await sell(b));
      expect(await books()).toBe(0);
    });

    it('both at the same moment, many times: the answer is what happened', async () => {
      let sold = 0;
      for (let i = 0; i < 30; i++) {
        const b = bill();
        const [a, lost, c] = await Promise.all([settle(b), sell(b), settle(b)]);
        if (lost.status === 201) {
          sold++;
          recorded(a, b, lost.body.data.receiptNo);
          recorded(c, b, lost.body.data.receiptNo);
        } else {
          refusedKey(lost);
          notRecorded(a);
          notRecorded(c);
        }
      }
      expect(await books()).toBe(sold);
    });
  });

  it('two questions at once about a bill that never arrived: one answer', async () => {
    const b = bill();
    for (const a of await Promise.all([settle(b), settle(b), settle(b)])) notRecorded(a);
    refusedKey(await sell(b));
  });

  it('the bill was voided since: says so, also when it was asked before', async () => {
    const b = bill();
    await sell(b);
    await settle(b);
    expect(
      (await send(`/sales/${b.body.id}/void`, `${b.key}-void`, { reason: 'Return' })).status,
    ).toBe(200);
    const res = await settle(b);
    expect(res.body.data).toMatchObject({ recorded: true, sale: { voided: true } });
  });

  it('the key was cleaned up after 24 h: the bill is still found by its id', async () => {
    const b = bill();
    const receiptNo = (await sell(b)).body.data.receiptNo;
    await admin.query(`DELETE FROM idempotency_keys WHERE tenant_id = $1::uuid`, [TENANT]);
    recorded(await settle(b), b, receiptNo); // it takes the free key …
    recorded(await settle(b), b, receiptNo);
    refusedKey(await sell(b)); // … so a re-send is refused, never a second bill
    expect(await push(b)).toMatchObject({ status: 'applied', response: { receiptNo } });
    expect(await books()).toBe(1);
  });

  it('a key used for something else, and no such bill: an error, never "not recorded"', async () => {
    const other = bill();
    await sell(other);
    const b = { ...bill(), key: other.key };
    refusedKey(await settle(b));
    const settledOther = bill();
    notRecorded(await settle(settledOther));
    refusedKey(await settle({ ...bill(), key: settledOther.key }));
  });

  it('only a pos device may ask, with a key and a real id', async () => {
    const b = bill();
    const backoffice = accessToken({
      tenantId: TENANT,
      userId: fixture.userId,
      role: 'owner',
      deviceId: fixture.backofficeDeviceId,
      deviceRole: 'backoffice',
    });
    const res = await send(`/sales/${b.body.id}/settle`, b.key, undefined, backoffice);
    expect(res.status).toBe(403);
    expect((await send('/sales/not-an-id/settle', b.key)).status).toBe(400);
    expect((await send(`/sales/${b.body.id}/settle`, ' ')).status).toBe(400);
    expect((await sell(b)).status).toBe(201); // none of them took the key
  });

  describe('a bill sold from a quote', () => {
    const quoteId = testId('settle-quote');
    const quoteStatus = async () =>
      (
        (await admin.query(`SELECT status FROM quotes WHERE tenant_id = $1::uuid AND id = $2`, [
          TENANT,
          quoteId,
        ])) as { status: string }[]
      )[0].status;

    beforeEach(() =>
      admin.query(
        `INSERT INTO quotes (tenant_id, id, quote_no, status, valid_until, subtotal, discount, total)
         VALUES ($1::uuid, $2, 'QT-SETTLE', 'open', now() + interval '30 days', 85, 0, 85)`,
        [TENANT, quoteId],
      ),
    );

    it('recorded: the bill, and the quote is converted', async () => {
      const b = bill({ quoteId });
      const receiptNo = (await sell(b)).body.data.receiptNo;
      recorded(await settle(b), b, receiptNo);
      expect(await quoteStatus()).toBe('converted');
    });

    it('not recorded: the late one leaves the quote open, for the next bill', async () => {
      const b = bill({ quoteId });
      notRecorded(await settle(b));
      refusedKey(await sell(b));
      expect(await quoteStatus()).toBe('open');
      expect((await sell(bill({ quoteId }))).status).toBe(201);
      expect(await books()).toBe(1);
    });
  });

  describe('a bill kept offline because this answer was lost too', () => {
    it('is recorded once, and the lost request is still refused', async () => {
      const b = bill();
      notRecorded(await settle(b));
      notRecorded(await settle(b)); // also in Redis
      const applied = await push(b);
      expect(applied).toMatchObject({ status: 'applied', response: { id: b.body.id } });
      expect(await push(b)).toMatchObject({ status: 'applied', response: applied.response });
      refusedKey(await sell(b));
      recorded(await settle(b), b, applied.response.receiptNo);
      expect(await books()).toBe(1);
    });

    it('two pushes of it at once: both applied, one bill', async () => {
      const b = bill();
      notRecorded(await settle(b));
      const results = await Promise.all([push(b), push(b)]);
      expect(results.map((r) => r.status)).toEqual(['applied', 'applied']);
      expect(await books()).toBe(1);
    });

    it('refused for its stock: the key goes back to "not recorded"', async () => {
      const b = bill();
      notRecorded(await settle(b));
      const items = [{ ...b.body.items[0], qty: 41 }];
      expect(
        await push(b, { items, subtotal: '3485.00', total: '3485.00' }),
      ).toMatchObject({ status: 'rejected', code: 'INSUFFICIENT_STOCK' });
      notRecorded(await settle(b));
      expect(await books()).toBe(0);
    });

    it('another bill under that key: refused', async () => {
      const b = bill();
      notRecorded(await settle(b));
      expect(await push({ ...bill(), key: b.key })).toMatchObject({
        status: 'rejected',
        code: 'IDEMPOTENCY_KEY_REUSED',
      });
      expect(await books()).toBe(0);
    });
  });
});
