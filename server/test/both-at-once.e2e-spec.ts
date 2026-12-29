import { randomUUID } from 'node:crypto';
import type { INestApplication } from '@nestjs/common';
import type { Redis } from 'ioredis';
import request from 'supertest';
import type { DataSource } from 'typeorm';
import {
  accessToken,
  createTestApp,
  resetTenant,
  seedMechanic,
  seedOpenShift,
  seedProduct,
  type TenantFixture,
} from './support/fixture.js';

// Two tills, or two taps, at the same moment. Each case is the job of one row lock: without
// it every request reads the state before the others and all of them pass. A race can pass a
// broken build by luck, so each runs several rounds; it never fails a good one.

const TENANT = '7e000000-0000-4000-8000-00000000000e';
const ROUNDS = 5;
const AT_ONCE = 6;
const MECHANIC_CREDIT = 'เครดิตช่าง';

describe('both at once (e2e)', () => {
  let app: INestApplication;
  let admin: DataSource;
  let cache: Redis;
  let fixture: TenantFixture;
  let token: string;
  let products: string[];

  beforeAll(async () => {
    ({ app, admin, cache } = await createTestApp());
  });
  afterAll(async () => {
    await resetTenant(admin, TENANT, { cache });
    await admin.query(`DELETE FROM tenants WHERE id = $1::uuid`, [TENANT]);
    await app?.close();
  });

  /** A fresh shop: one part per till (20 in stock, 100 baht), a mechanic, an open drawer. */
  async function shop(mechanic: { creditLimit?: number; creditBalance?: number } = {}) {
    fixture = await resetTenant(admin, TENANT, { cache });
    // The rate limit of a demo shop is not what is under test.
    await admin.query(`UPDATE tenants SET plan = 'loadtest' WHERE id = $1::uuid`, [TENANT]);
    products = Array.from({ length: AT_ONCE }, () => randomUUID());
    for (const [i, id] of products.entries()) {
      await seedProduct(admin, TENANT, {
        id, partNo: `R${i}`, name: `r${i}`, price: 100, cost: 50, stock: 20,
      });
    }
    await seedOpenShift(admin, TENANT, fixture.posDeviceId);
    token = accessToken({
      tenantId: TENANT,
      userId: fixture.userId,
      role: 'owner',
      deviceId: fixture.posDeviceId,
      deviceRole: 'pos',
    });
    return seedMechanic(admin, TENANT, {
      id: randomUUID(), code: 'M', name: 'm', creditLimit: 100_000, ...mechanic,
    });
  }

  const post = (path: string, body: object) =>
    request(app.getHttpServer())
      .post(`/api/v1${path}`)
      .set('Authorization', `Bearer ${token}`)
      .set('Idempotency-Key', randomUUID())
      .send(body);

  const item = (i: number) => ({
    lineNo: 1, productId: products[i], partNo: `R${i}`, name: `r${i}`, qty: 1, price: '100.00',
  });
  const bill = (i: number, mechanicId: string | null) => ({
    id: randomUUID(),
    subtotal: '100.00',
    discount: '0.00',
    total: '100.00',
    paymentMethod: mechanicId ? MECHANIC_CREDIT : 'เงินสด',
    mechanicId,
    items: [item(i)],
  });
  const sold = async (i: number, mechanicId: string | null) => {
    const body = bill(i, mechanicId);
    expect((await post('/sales', body)).status).toBe(201);
    return body.id;
  };
  const voided = (saleId: string) => post(`/sales/${saleId}/void`, { reason: 'x' });
  const returned = (saleId: string, refundMethod: string) =>
    post('/returns', { saleId, refundMethod, reason: 'x', items: [item(0)] });

  /** How many passed, how many were refused with 409, and the body of anything else. */
  const tally = async (requests: request.Test[]) => {
    const answers = await Promise.all(requests);
    return {
      passed: answers.filter((r) => r.status < 300).length,
      refused: answers.filter((r) => r.status === 409).length,
      other: answers.filter((r) => r.status >= 300 && r.status !== 409).map((r) => r.text),
    };
  };
  const oneOf = (n: number) => ({ passed: 1, refused: n - 1, other: [] });
  const stockOf = async (i: number) =>
    (
      await admin.query(`SELECT stock FROM products WHERE tenant_id = $1::uuid AND id = $2`, [
        TENANT, products[i],
      ])
    )[0].stock as number;

  it('bills on credit that each fill the limit exactly: one passes', async () => {
    for (let round = 0; round < ROUNDS; round++) {
      const mechanic = await shop({ creditLimit: 100 });
      const bills = products.map((_, i) => post('/sales', bill(i, mechanic)));
      expect(await tally(bills)).toEqual(oneOf(AT_ONCE));
    }
  });

  it('payments that each settle the whole tab: the money is taken once', async () => {
    for (let round = 0; round < ROUNDS; round++) {
      const mechanic = await shop({ creditBalance: 100 });
      const payments = products.map(() =>
        post(`/mechanics/${mechanic}/credit-payments`, { amount: '100.00', paymentMethod: 'เงินสด' }),
      );
      expect(await tally(payments)).toEqual(oneOf(AT_ONCE));
    }
  });

  it('voids of one bill: the stock comes back once', async () => {
    for (let round = 0; round < ROUNDS; round++) {
      await shop();
      const sale = await sold(0, null);
      expect(await tally(products.map(() => voided(sale)))).toEqual(oneOf(AT_ONCE));
      expect(await stockOf(0)).toBe(20);
    }
  });

  it('a void and a full return of one bill: one of them wins', async () => {
    for (let round = 0; round < ROUNDS * 2; round++) {
      await shop();
      const sale = await sold(0, null);
      expect(await tally([voided(sale), returned(sale, 'เงินสด')])).toEqual(oneOf(2));
      expect(await stockOf(0)).toBe(20);
    }
  });

  it('two openings of the drawer: one is active', async () => {
    for (let round = 0; round < ROUNDS; round++) {
      await shop();
      await admin.query(`DELETE FROM shifts WHERE tenant_id = $1::uuid`, [TENANT]);
      const { other } = await tally(
        products.map(() => post('/shifts/open', { id: randomUUID(), startingCash: '0.00' })),
      );
      expect(other).toEqual([]);
      const [open] = await admin.query(
        `SELECT count(*)::int AS n FROM shifts WHERE tenant_id = $1::uuid AND is_active`,
        [TENANT],
      );
      expect(open.n).toBe(1);
    }
  });

  it('sales, voids, returns and payments of one mechanic and one part: none is a deadlock', async () => {
    for (let round = 0; round < ROUNDS * 2; round++) {
      const mechanic = await shop({ creditBalance: 5000 });
      const old: string[] = [];
      for (let i = 0; i < 6; i++) old.push(await sold(0, mechanic));
      const mixed = [
        ...old.slice(0, 3).map(voided),
        ...old.slice(3).map((sale) => returned(sale, 'หักจากเครดิต')),
        ...old.map(() => post('/sales', bill(0, mechanic))),
        ...old.slice(0, 3).map(() =>
          post(`/mechanics/${mechanic}/credit-payments`, { amount: '1.00', paymentMethod: 'เงินสด' }),
        ),
      ];
      expect(await tally(mixed)).toEqual({ passed: mixed.length, refused: 0, other: [] });
    }
  });
});
