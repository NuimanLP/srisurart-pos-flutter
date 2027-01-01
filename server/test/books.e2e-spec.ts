import { createHash } from 'node:crypto';
import type { INestApplication } from '@nestjs/common';
import type { Redis } from 'ioredis';
import request from 'supertest';
import type { DataSource, QueryRunner } from 'typeorm';
import { checkBooks } from '../src/books/books-check.js';
import { newUuid } from '../src/common/ids.js';
import { REDIS_QUEUE } from '../src/infra/redis.module.js';
import { JOB_BOOKS_CHECK } from '../src/queue/queue.constants.js';
import { MaintenanceProcessor } from '../src/queue/processors/maintenance.processor.js';
import { QueueProcessorsModule } from '../src/queue/queue.module.js';
import {
  accessToken,
  createTestApp,
  resetTenant,
  seedCustomer,
  seedMechanic,
  seedOpenShift,
  seedProduct,
  type TenantFixture,
} from './support/fixture.js';

// Can the books go wrong without anybody noticing? What the database refuses, what the owner
// is told, and what the nightly comparison (src/books) finds.
const TENANT = 'abababab-7777-4777-8777-abababababab';
const CREDIT = 'เครดิตช่าง';
const CASH = 'เงินสด';
const OFF_THE_TAB = 'หักจากเครดิต';
const DEVICE_TOKEN = 'books-device-token';

interface Line { productId: string; name: string; qty: number; price: string }

describe('the books (e2e)', () => {
  let app: INestApplication;
  let admin: DataSource;
  let cache: Redis;
  let fx: TenantFixture;
  let token: string;

  const post = (path: string, body: object, key = newUuid()) =>
    request(app.getHttpServer())
      .post(`/api/v1${path}`)
      .set('Authorization', `Bearer ${token}`)
      .set('X-Device-Token', DEVICE_TOKEN)
      .set('Idempotency-Key', key)
      .send(body);
  const push = async (type: string, payload: object) => {
    const op = { opId: newUuid(), type, idempotencyKey: newUuid(), payload };
    const res = await post('/sync/push', { ops: [op], outboxRemaining: 1 });
    return res.body.data.results[0];
  };
  const line = (productId: string, qty: number, price = 100): Line => ({
    productId, name: 'x', qty, price: price.toFixed(2),
  });
  const bill = (items: Line[], more: object = {}) => {
    const total = items.reduce((sum, i) => sum + i.qty * Number(i.price), 0).toFixed(2);
    return { id: newUuid(), subtotal: total, discount: '0.00', total, paymentMethod: CASH, items, ...more };
  };
  const part = (n: number, stock = 100) =>
    seedProduct(admin, TENANT, { id: newUuid(), partNo: `P-${n}`, name: `P${n}`, price: 100, cost: 50, stock });
  const mechanic = () =>
    seedMechanic(admin, TENANT, { id: newUuid(), code: 'M001', name: 'ช่าง', creditLimit: 1_000_000 });
  const reviewItems = () =>
    admin.query(
      `SELECT ref_id, details FROM owner_review_items WHERE tenant_id = $1 AND kind = 'credit_not_deducted'`,
      [TENANT],
    );

  /** Runs [work] as the app does (its role, one shop), then takes it all back. */
  const asApp = async <T>(work: (run: QueryRunner) => Promise<T>): Promise<T> => {
    const run = admin.createQueryRunner();
    await run.connect();
    await run.startTransaction();
    try {
      await run.query(`SET LOCAL ROLE pos_app`);
      await run.query(`SELECT set_config('app.tenant_id', $1, true)`, [TENANT]);
      return await work(run);
    } finally {
      await run.rollbackTransaction();
      await run.release();
    }
  };

  beforeAll(async () => {
    ({ app, admin, cache } = await createTestApp([QueueProcessorsModule]));
  });
  afterAll(async () => {
    await resetTenant(admin, TENANT, { cache });
    await admin.query(`DELETE FROM tenants WHERE id = $1`, [TENANT]);
    await app?.close();
  });
  beforeEach(async () => {
    fx = await resetTenant(admin, TENANT, { cache });
    await admin.query(`UPDATE devices SET token_hash = $1 WHERE id = $2`, [
      createHash('sha256').update(DEVICE_TOKEN).digest('hex'), fx.posDeviceId,
    ]);
    await seedOpenShift(admin, TENANT, fx.posDeviceId, { userId: fx.userId, startingCash: 1000 });
    token = accessToken({
      tenantId: TENANT, userId: fx.userId, role: 'owner', deviceId: fx.posDeviceId, deviceRole: 'pos',
    });
  });

  describe('more comes off a tab than is on it', () => {
    /** A credit bill of 1,000 of which the mechanic already paid [paid]. */
    const paidBill = async (paid: string, offline = false) => {
      const p = await part(1);
      const m = await mechanic();
      const b = bill([line(p, 10)], { paymentMethod: CREDIT, mechanicId: m, mechanicName: 'ช่าง' });
      if (offline) expect((await push('sale.create', b)).status).toBe('applied');
      else expect((await post('/sales', b)).status).toBe(201);
      expect((await post(`/mechanics/${m}/credit-payments`, { amount: paid, paymentMethod: CASH })).status).toBe(201);
      return { b, m, note: { id: newUuid(), saleId: b.id, refundMethod: OFF_THE_TAB, items: [line(p, 10)] } };
    };

    it('a return says how much could not be taken off, also when it is sent again', async () => {
      const { b, m, note } = await paidBill('800.00');
      const res = await post('/returns', note);
      expect(res.status).toBe(201);
      expect(res.body.data).toMatchObject({ refundTotal: '1000.00', mechanicCreditBalanceAfter: '0.00', creditNotDeducted: '800.00' });
      const again = await post('/returns', note);
      expect(again.body.data.creditNotDeducted).toBe('800.00');
      expect(await reviewItems()).toEqual([{
        ref_id: note.id,
        details: {
          mechanicId: m, mechanicName: 'ช่าง', receiptNo: res.body.data.receiptNo, saleId: b.id,
          cnNo: res.body.data.cnNo, amount: '1000.00', notDeducted: '800.00',
        },
      }]);
    });

    it('a void says it too', async () => {
      const { b } = await paidBill('1000.00');
      const res = await post(`/sales/${b.id}/void`, { reason: 'x' });
      expect(res.body.data).toMatchObject({ voided: true, creditNotDeducted: '1000.00' });
      expect(await reviewItems()).toMatchObject([{ ref_id: b.id, details: { cnNo: null, notDeducted: '1000.00' } }]);
    });

    it('the void of a cash bill says nothing: it was never on the tab', async () => {
      const b = bill([line(await part(1), 10)], { mechanicId: await mechanic(), mechanicName: 'ช่าง' });
      expect((await post('/sales', b)).status).toBe(201);
      const res = await post(`/sales/${b.id}/void`, { reason: 'x' });
      expect(res.body.data).toMatchObject({ voided: true, creditNotDeducted: '0.00' });
      expect(await reviewItems()).toEqual([]);
    });

    it('so do a return and a void made offline', async () => {
      const first = await paidBill('300.00');
      const returned = await push('return.create', first.note);
      expect(returned).toMatchObject({ status: 'applied', response: { creditNotDeducted: '300.00' } });
      const replayed = await push('return.create', first.note);
      expect(replayed.response.creditNotDeducted).toBe('300.00');

      fx = await resetTenantAgain();
      const second = await paidBill('400.00', true);
      const voided = await push('sale.void_offline', { saleId: second.b.id, reason: 'x' });
      expect(voided).toMatchObject({ status: 'applied', response: { creditNotDeducted: '400.00' } });
      expect(await reviewItems()).toHaveLength(1);
    });

    it('nothing is said when the tab covers it', async () => {
      const { note } = await paidBill('0.01');
      const res = await post('/returns', { ...note, items: [{ ...note.items[0], qty: 1 }] });
      expect(res.body.data.creditNotDeducted).toBe('0.00');
      expect(await reviewItems()).toEqual([]);
    });

    const resetTenantAgain = async () => {
      const again = await resetTenant(admin, TENANT, { cache });
      await admin.query(`UPDATE devices SET token_hash = $1 WHERE id = $2`, [
        createHash('sha256').update(DEVICE_TOKEN).digest('hex'), again.posDeviceId,
      ]);
      await seedOpenShift(admin, TENANT, again.posDeviceId, { userId: again.userId });
      token = accessToken({
        tenantId: TENANT, userId: again.userId, role: 'owner', deviceId: again.posDeviceId, deviceRole: 'pos',
      });
      return again;
    };
  });

  it('the opening stock of a new part is in the stock ledger', async () => {
    const body = { name: 'n', nameTH: 'n', category: 'c', brand: 'b', price: '10.00', cost: '1.00', minStock: 0 };
    const withStock = await post('/products', { ...body, partNo: 'N-1', stock: 5 });
    const without = await post('/products', { ...body, partNo: 'N-2', stock: 0 });
    expect([withStock.status, without.status]).toEqual([201, 201]);
    expect(
      await admin.query(
        `SELECT product_id, part_no, delta, type, note, stock_after FROM movements WHERE tenant_id = $1`, [TENANT],
      ),
    ).toEqual([{
      product_id: withStock.body.data.id, part_no: 'N-1', delta: 5, type: 'adjustment-in',
      note: 'สต็อกเริ่มต้น', stock_after: 5,
    }]);
  });

  describe('a bill sent again under its id', () => {
    it('with other goods for the same money is refused, not answered with the old bill', async () => {
      const [p, q] = [await part(1), await part(2)];
      const b = bill([line(p, 1)]);
      expect((await post('/sales', b)).status).toBe(201);
      for (const items of [[line(q, 1)], [line(p, 2, 50)], [line(p, 1), line(q, 1, 0)]]) {
        const res = await post('/sales', { ...b, items });
        expect([res.status, res.body.error?.code ?? res.body.code]).toEqual([409, 'SALE_ID_REUSED']);
        expect(await push('sale.create', { ...b, items })).toMatchObject({ status: 'rejected', code: 'CLIENT_ID_REUSED' });
      }
    });

    it('with the same goods is the same bill, in any order, and even if its lines no longer read', async () => {
      const [p, q] = [await part(1), await part(2)];
      const b = bill([line(p, 1), line(q, 2)]);
      const first = await post('/sales', b);
      for (const items of [b.items, [...b.items].reverse()]) {
        const res = await post('/sales', { ...b, items });
        expect([res.status, res.body.data?.receiptNo]).toEqual([201, first.body.data.receiptNo]);
      }
      for (const items of [b.items, undefined, [{ productId: p, qty: 'x', price: '1.234' }]]) {
        expect(await push('sale.create', { ...b, items })).toMatchObject({ status: 'applied' });
      }
      expect(await admin.query(`SELECT stock FROM products WHERE id = ANY($1) ORDER BY part_no`, [[p, q]]))
        .toEqual([{ stock: 99 }, { stock: 98 }]);
    });
  });

  describe('the database', () => {
    const insertSale = (money: [number, number, number]) => (run: QueryRunner) =>
      run.query(
        `INSERT INTO sales (tenant_id, id, receipt_no, subtotal, discount, total, payment_method)
         VALUES ($1, $2, 'X', $3, $4, $5, '${CASH}')`,
        [TENANT, newUuid(), ...money],
      );
    const insertReturn = (saleId: string, money: [number, number, number]) => (run: QueryRunner) =>
      run.query(
        `INSERT INTO returns (tenant_id, id, cn_no, sale_id, receipt_no, refund_subtotal, refund_discount, refund_total, refund_method)
         VALUES ($1, $2, 'X', $3, 'X', $4, $5, $6, '${CASH}')`,
        [TENANT, newUuid(), saleId, ...money],
      );

    it('refuses a bill, a line or a credit note whose money is wrong', async () => {
      const b = bill([line(await part(1), 1)]);
      await post('/sales', b);
      for (const [name, work, constraint] of [
        ['total too low', insertSale([100, 0, 40]), 'ck_sales_money'],
        ['total too high', insertSale([100, 10, 100]), 'ck_sales_money'],
        ['negative total', insertSale([-5, 0, -5]), 'ck_sales_money'],
        ['negative discount', insertSale([100, -5, 105]), 'ck_sales_money'],
        ['note total wrong', insertReturn(b.id, [100, 0, 50]), 'ck_returns_money'],
        ['negative line price', (run: QueryRunner) => run.query(`UPDATE sale_items SET price = -1`), 'ck_sale_items_price'],
      ] as const) {
        await expect(asApp(work), name).rejects.toThrow(constraint);
      }
    });

    it('refuses a credit bill without a mechanic, from the app only', async () => {
      const b = bill([line(await part(1), 2)]);
      expect((await post('/sales', b)).status).toBe(201);
      const onCredit = (run: QueryRunner) =>
        run.query(`UPDATE sales SET payment_method = '${CREDIT}' WHERE id = $1`, [b.id]);
      const insert = (run: QueryRunner) =>
        run.query(
          `INSERT INTO sales (tenant_id, id, receipt_no, subtotal, discount, total, payment_method)
           VALUES ($1, $2, 'X', 1, 0, 1, '${CREDIT}')`,
          [TENANT, newUuid()],
        );
      for (const work of [onCredit, insert]) {
        await expect(asApp(work)).rejects.toMatchObject({ code: '23514', constraint: 'tg_sales_credit_mechanic' });
      }

      // One that is already there, from an older release or an import, can still be undone.
      await admin.query(`UPDATE sales SET payment_method = '${CREDIT}' WHERE id = $1`, [b.id]);
      const res = await post(`/sales/${b.id}/void`, { reason: 'x' });
      expect([res.status, res.body.data.voided, res.body.data.creditNotDeducted]).toEqual([200, true, '0.00']);
    });

    it('takes what the old app could write', async () => {
      const b = bill([line(await part(1), 1)]);
      await post('/sales', b);
      // A piece taken out of the cart after the discount was typed: more discount than goods, and
      // the total stops at 0 (CheckoutScreen.jsx:86). A return of it went below 0 (db.js:302-304).
      await asApp(insertSale([100, 150, 0]));
      await asApp(insertReturn(b.id, [100, 150, -50]));
      // Three figures rounded each for itself.
      await asApp(insertSale([10.01, 3.33, 6.67]));
    });
  });

  describe('the nightly comparison', () => {
    /** One of everything a shop does in a day. */
    const aDay = async () => {
      const [p, q] = [await part(1), await part(2)];
      const m = await mechanic();
      const c = await seedCustomer(admin, TENANT, { id: newUuid(), code: 'C1', name: 'c' });
      const onCredit = bill([line(p, 3, 33.33), line(q, 1)], { paymentMethod: CREDIT, mechanicId: m, customerId: c });
      const cash = bill([line(p, 1)], { customerId: c });
      const voided = bill([line(q, 2)], { paymentMethod: CREDIT, mechanicId: m });
      for (const b of [onCredit, cash, voided]) expect((await post('/sales', b)).status).toBe(201);
      const po = await post('/purchase-orders', { supplier: 'S', items: [{ partNo: 'P-1', name: 'x', qty: 7, cost: '41.11' }] });
      const rest = [
        await post('/returns', { saleId: onCredit.id, refundMethod: OFF_THE_TAB, items: [line(p, 1, 33.33)] }),
        await post(`/mechanics/${m}/credit-payments`, { amount: '50.00', paymentMethod: CASH }),
        await post(`/sales/${voided.id}/void`, { reason: 'x' }),
        await post(`/purchase-orders/${po.body.data.id}/receive`, {}),
        await post(`/products/${q}/adjust-stock`, { delta: -500, type: 'adjustment-out' }),
      ];
      expect(rest.map((r) => r.status < 300)).toEqual(rest.map(() => true));
      return { p, m, c, onCredit, cash };
    };

    it('finds nothing after an ordinary day, and each thing that is changed behind its back', async () => {
      const { p, m, c, onCredit, cash } = await aDay();
      expect(await asApp((run) => checkBooks(run.manager))).toEqual([]);

      const wrong: [sql: string, checks: string[]][] = [
        [`UPDATE sales SET subtotal = 50, total = 50 WHERE id = '${cash.id}'`, ['01', '15']],
        [`DELETE FROM sale_items WHERE sale_id = '${cash.id}'`, ['01', '02']],
        [`UPDATE return_items SET qty = 50`, ['03', '04', '06', '11']],
        [`UPDATE sales SET voided = true WHERE id = '${cash.id}'`, ['10', '15', '16']],
        [`UPDATE products SET stock = stock + 5 WHERE id = '${p}'`, ['08']],
        [`UPDATE mechanics SET credit_balance = credit_balance + 10 WHERE id = '${m}'`, ['13']],
        [`UPDATE mechanics SET total_sales = 1 WHERE id = '${m}'`, ['14']],
        [`UPDATE customers SET total_spend = 1 WHERE id = '${c}'`, ['15']],
        [`UPDATE customers SET points = points + 1 WHERE id = '${c}'`, ['16']],
        // The app's own role is refused this one.
        [`RESET ROLE; UPDATE sales SET mechanic_id = NULL WHERE id = '${onCredit.id}'; SET LOCAL ROLE pos_app`, ['13', '14', '17']],
        [`UPDATE sales SET shift_id = NULL WHERE id = '${cash.id}'`, ['18 money taken outside any shift (sale)']],
        [`UPDATE sales SET shift_id = '${newUuid()}' WHERE id = '${cash.id}'`, ['19']],
        [`UPDATE shifts SET opened_at = now() + interval '1 day'`, ['20']],
        [`UPDATE doc_counters SET last_no = 0 WHERE doc_type = 'receipt'`, ['23']],
        [`UPDATE sales SET payment_method = 'abc' WHERE id = '${cash.id}'`, ['29']],
      ];
      for (const [sql, checks] of wrong) {
        const found = await asApp(async (run) => {
          await run.query(sql);
          return checkBooks(run.manager);
        });
        const names = [...new Set(found.map((d) => d.check))];
        for (const check of checks) expect(names.some((n) => n.startsWith(check)), `${sql}: ${names}`).toBe(true);
        for (const d of found) expect(d.count).toBeGreaterThan(0);
      }
    });

    it('agrees with a tab that stopped at 0, because the owner was told', async () => {
      const p = await part(1);
      const m = await mechanic();
      const returned = bill([line(p, 10)], { paymentMethod: CREDIT, mechanicId: m });
      await post('/sales', returned);
      await post(`/mechanics/${m}/credit-payments`, { amount: '800.00', paymentMethod: CASH });
      await post('/returns', { saleId: returned.id, refundMethod: OFF_THE_TAB, items: returned.items });
      const voided = bill([line(p, 1)], { paymentMethod: CREDIT, mechanicId: m });
      await post('/sales', voided);
      await post(`/mechanics/${m}/credit-payments`, { amount: '60.00', paymentMethod: CASH });
      await post(`/sales/${voided.id}/void`, { reason: 'x' });
      expect(await reviewItems()).toHaveLength(2);
      expect(await asApp((run) => checkBooks(run.manager))).toEqual([]);
    });

    it('agrees with a tab that was overpaid on purpose', async () => {
      const m = await mechanic();
      await post('/sales', bill([line(await part(1), 1)], { paymentMethod: CREDIT, mechanicId: m }));
      const paid = await post(`/mechanics/${m}/credit-payments`, { amount: '130.00', paymentMethod: CASH, allowOverpayment: true });
      expect(paid.status).toBe(201);
      expect(await asApp((run) => checkBooks(run.manager))).toEqual([]);
    });

    it('sees one shop only', async () => {
      const other = 'abababab-8888-4888-8888-abababababab';
      await resetTenant(admin, other, { cache });
      await admin.query(
        `INSERT INTO sales (tenant_id, id, receipt_no, subtotal, discount, total, payment_method)
         VALUES ($1, $2, 'X', 1, 0, 1, '${CASH}')`, [other, newUuid()],
      );
      expect(await asApp((run) => checkBooks(run.manager))).toEqual([]);
      await resetTenant(admin, other, { cache });
      await admin.query(`DELETE FROM tenants WHERE id = $1`, [other]);
    });

    it('as a job: speaks up when the differences change, not because there are some', async () => {
      const { p } = await aDay();
      const redis = app.get<Redis>(REDIS_QUEUE);
      await redis.del('pos:books-check');
      const night = () =>
        app.get(MaintenanceProcessor).process({
          id: newUuid(), name: JOB_BOOKS_CHECK, queueName: 'maintenance', attemptsMade: 0, opts: {},
          data: { tenantId: TENANT, correlationId: 'test' },
        } as never) as Promise<{ changed?: boolean; skipped?: boolean }>;
      const gauges = async () => {
        const { text } = await request(app.getHttpServer()).get('/metrics');
        const read = (name: string) => Number(text.match(new RegExp(`^${name} (\\d+)$`, 'm'))?.[1]);
        return {
          checked: read('pos_books_checked_timestamp_seconds') > 0,
          changed: read('pos_books_changed_timestamp_seconds') > 0,
          differences: read('pos_books_differences'),
        };
      };

      expect(await gauges()).toEqual({ checked: false, changed: false, differences: 0 });
      expect((await night()).changed).toBe(false);
      expect(await gauges()).toEqual({ checked: true, changed: false, differences: 0 });

      await admin.query(`UPDATE products SET stock = stock + 5 WHERE id = $1`, [p]);
      expect((await night()).changed).toBe(true);
      expect(await gauges()).toEqual({ checked: true, changed: true, differences: 1 });
      expect((await night()).changed).toBe(false);
      // Still one row, but further out.
      await admin.query(`UPDATE products SET stock = stock + 5 WHERE id = $1`, [p]);
      expect((await night()).changed).toBe(true);

      await admin.query(`UPDATE tenants SET status = 'suspended' WHERE id = $1`, [TENANT]);
      expect((await night()).skipped).toBe(true);
      expect(await redis.hexists('pos:books-check', TENANT)).toBe(0);
    });
  });
});
