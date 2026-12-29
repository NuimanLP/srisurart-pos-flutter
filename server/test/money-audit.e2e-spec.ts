import { createHash, randomUUID } from 'node:crypto';
import request from 'supertest';
import { afterAll, beforeAll, beforeEach, describe, expect, it } from 'vitest';
import {
  accessToken,
  createTestApp,
  resetTenant,
  seedCustomer,
  seedMechanic,
  seedOpenShift,
  seedProduct,
  type TenantFixture,
  type TestApp,
} from './support/fixture.js';

/**
 * Who changed money, and from which device. Before this, a price, a refund, a credit limit or a
 * deleted customer left nothing in `audit_log`: the shop could see that a figure was wrong and
 * not who made it so. One row per change, in the change's own transaction, ids only.
 */
const TENANT = '5ec0a0d1-0000-4000-8000-00000000000a';

describe('audit rows for money and deletions', () => {
  let t: TestApp;
  let shop: TenantFixture;
  let product: string, customer: string, mechanic: string;

  const call = (method: 'post' | 'patch' | 'delete', path: string, body: object = {}, key: string = randomUUID()) =>
    request(t.app.getHttpServer())
      [method](`/api/v1${path}`)
      .set(
        'Authorization',
        `Bearer ${accessToken({
          tenantId: shop.tenantId,
          userId: shop.userId,
          deviceId: shop.posDeviceId,
          deviceRole: 'pos',
        })}`,
      )
      .set('Idempotency-Key', key)
      .send(body);

  const audits = () =>
    t.admin.query(
      `SELECT action, entity, entity_id, user_id, device_id, before, after
         FROM audit_log WHERE tenant_id = $1::uuid ORDER BY id`,
      [TENANT],
    ) as Promise<Record<string, unknown>[]>;

  const by = () => ({ user_id: shop.userId, device_id: shop.posDeviceId });

  const sell = async (paymentMethod = 'เงินสด') => {
    const res = await call('post', '/sales', {
      id: randomUUID(),
      subtotal: '2000.00',
      discount: '0.00',
      total: '2000.00',
      paymentMethod,
      items: [{ lineNo: 1, productId: product, name: 'Pad', qty: 2, price: '1000.00' }],
    });
    expect(res.status).toBe(201);
    return res.body.data.id as string;
  };

  beforeAll(async () => {
    t = await createTestApp();
  });
  afterAll(async () => {
    await t.app.close();
  });
  beforeEach(async () => {
    shop = await resetTenant(t.admin, TENANT, { cache: t.cache });
    product = await seedProduct(t.admin, TENANT, { id: randomUUID(), partNo: 'P-1', name: 'Pad', price: 1000, cost: 600, stock: 20 });
    customer = await seedCustomer(t.admin, TENANT, { id: randomUUID(), code: 'C-1', name: 'ลูกค้าลับ' });
    mechanic = await seedMechanic(t.admin, TENANT, { id: randomUUID(), code: 'M-1', name: 'ช่างลับ', creditLimit: 5000, creditBalance: 900 });
    await seedOpenShift(t.admin, TENANT, shop.posDeviceId, { userId: shop.userId });
  });

  it('price and cost: old and new, only what changed, nothing when nothing did', async () => {
    expect((await call('patch', `/products/${product}`, { price: '1.00', name: 'Pad 2' })).status).toBe(200);
    expect((await call('patch', `/products/${product}`, { price: '1.00', cost: '5.00' })).status).toBe(200);
    // The edit form sends every field: an unchanged price is not a price change.
    expect((await call('patch', `/products/${product}`, { price: '1.00', cost: '5.00', name: 'Pad 3' })).status).toBe(200);

    expect(await audits()).toEqual([
      { action: 'product.price_change', entity: 'product', entity_id: product, ...by(), before: { price: '1000.00' }, after: { price: '1.00' } },
      { action: 'product.price_change', entity: 'product', entity_id: product, ...by(), before: { cost: '600.00' }, after: { cost: '5.00' } },
    ]);
  });

  it('two price edits at once: each row starts where the other ended', async () => {
    const res = await Promise.all([
      call('patch', `/products/${product}`, { price: '700.00' }),
      call('patch', `/products/${product}`, { price: '800.00' }),
    ]);
    expect(res.map((r) => r.status)).toEqual([200, 200]);
    const rows = (await audits()) as { before: { price: string }; after: { price: string } }[];
    expect(rows).toHaveLength(2);
    expect(rows.map((r) => r.before.price).sort()).toEqual(['1000.00', rows.find((r) => r.before.price === '1000.00')!.after.price].sort());
  });

  it('a product delete once, not again for a product already gone', async () => {
    expect((await call('delete', `/products/${product}`)).status).toBe(200);
    expect((await call('delete', `/products/${product}`)).status).toBe(200);
    expect(await audits()).toEqual([
      { action: 'product.delete', entity: 'product', entity_id: product, ...by(), before: { price: '1000.00', cost: '600.00', stock: 20 }, after: null },
    ]);
  });

  it('a refund, once, even when the same request comes twice', async () => {
    const saleId = await sell();
    expect(await audits()).toEqual([]); // the sale itself writes none: it has its own row and stays as fast
    const body = {
      id: randomUUID(),
      saleId,
      refundMethod: 'เงินสด',
      reason: 'ลูกค้าลับ คืนของ',
      items: [{ productId: product, name: 'Pad', qty: 1, price: '1000.00', originalQty: 2 }],
    };
    const first = await call('post', '/returns', body);
    expect(first.status).toBe(201);
    expect((await call('post', '/returns', body)).status).toBe(201);
    expect(await audits()).toEqual([
      {
        action: 'return.create',
        entity: 'return',
        entity_id: body.id,
        ...by(),
        before: null,
        after: {
          cnNo: first.body.data.cnNo,
          saleId,
          refundTotal: '1000.00',
          refundMethod: 'เงินสด',
          shiftId: first.body.data.shiftId,
          saleVoided: false,
        },
      },
    ]);
  });

  it('a refused refund leaves no row', async () => {
    const saleId = await sell();
    const res = await call('post', '/returns', {
      saleId,
      refundMethod: 'เงินสด',
      reason: '',
      items: [{ productId: product, name: 'Pad', qty: 3, price: '1000.00', originalQty: 2 }],
    });
    expect(res.status).toBe(409);
    expect(await audits()).toEqual([]);
  });

  it('a credit limit, changed or given to a new mechanic', async () => {
    expect((await call('patch', `/mechanics/${mechanic}`, { creditLimit: '999999.00', note: 'x' })).status).toBe(200);
    expect((await call('patch', `/mechanics/${mechanic}`, { creditLimit: '999999.00', note: 'y' })).status).toBe(200);
    const made = await call('post', '/mechanics', { name: 'ช่างใหม่', creditLimit: '5000.00' });
    expect(made.status).toBe(201);
    expect((await call('post', '/mechanics', { name: 'ไม่มีวงเงิน' })).status).toBe(201);
    expect(await audits()).toEqual([
      { action: 'mechanic.credit_limit', entity: 'mechanic', entity_id: mechanic, ...by(), before: { creditLimit: '5000.00' }, after: { creditLimit: '999999.00' } },
      { action: 'mechanic.credit_limit', entity: 'mechanic', entity_id: made.body.data.id, ...by(), before: null, after: { creditLimit: '5000.00' } },
    ]);
  });

  it('a debt payment: one row, under its own name when it is more than the debt', async () => {
    const pay = await call('post', `/mechanics/${mechanic}/credit-payments`, { amount: '300.00', paymentMethod: 'เงินสด' });
    expect(pay.status).toBe(201);
    const over = await call('post', `/mechanics/${mechanic}/credit-payments`, { amount: '700.00', paymentMethod: 'เงินสด', allowOverpayment: true });
    expect(over.status).toBe(201);
    expect(await audits()).toEqual([
      {
        action: 'mechanic.credit_payment', entity: 'mechanic', entity_id: mechanic, ...by(), before: null,
        after: { creditPaymentId: pay.body.data.id, receiptNo: pay.body.data.receiptNo, amount: '300.00', creditBalanceBefore: '900.00', creditBalanceAfter: '600.00' },
      },
      {
        action: 'mechanic.credit_payment_overpayment', entity: 'mechanic', entity_id: mechanic, ...by(), before: null,
        after: { creditPaymentId: over.body.data.id, receiptNo: over.body.data.receiptNo, amount: '700.00', creditBalanceBefore: '600.00', creditBalanceAfter: '0.00' },
      },
    ]);
  });

  it('cash put in and taken out of the drawer', async () => {
    const cashIn = await call('post', '/shifts/current/entries', { type: 'in', amount: '500.00', note: 'ลูกค้าลับ' });
    const out = await call('post', '/shifts/current/entries', { type: 'out', amount: '100.00', note: 'x' });
    expect([cashIn.status, out.status]).toEqual([201, 201]);
    expect(await audits()).toEqual([
      { action: 'drawer.entry', entity: 'drawer_entry', entity_id: cashIn.body.data.id, ...by(), before: null, after: { shiftId: cashIn.body.data.shiftId, type: 'in', amount: '500.00' } },
      { action: 'drawer.entry', entity: 'drawer_entry', entity_id: out.body.data.id, ...by(), before: null, after: { shiftId: out.body.data.shiftId, type: 'out', amount: '100.00' } },
    ]);
  });

  it('work done offline: one row, naming the till that sent it, also when it is sent twice', async () => {
    const token = `money-audit-${randomUUID()}`;
    await t.admin.query(`UPDATE devices SET token_hash = $1 WHERE tenant_id = $2::uuid AND id = $3`, [
      createHash('sha256').update(token).digest('hex'),
      TENANT,
      shop.posDeviceId,
    ]);
    const id = randomUUID();
    const op = {
      opId: randomUUID(),
      idempotencyKey: `k-${id}`,
      type: 'drawer.entry',
      payload: { id, type: 'out', amount: '40.00', note: 'ลูกค้าลับ', createdAt: new Date().toISOString() },
    };
    for (let i = 0; i < 2; i++) {
      const res = await request(t.app.getHttpServer())
        .post('/api/v1/sync/push')
        .set('X-Device-Token', token)
        .send({ outboxRemaining: 0, ops: [op] });
      expect(res.status).toBe(200);
    }
    const rows = await audits();
    expect(rows).toHaveLength(1);
    expect(rows[0]).toMatchObject({ action: 'drawer.entry', entity_id: id, device_id: shop.posDeviceId, after: { type: 'out', amount: '40.00' } });
    expect(rows[0].user_id).toBeTruthy();
  });

  it('tax settings, not the shop\'s address', async () => {
    expect((await call('patch', '/settings', { taxRate: 0, taxId: '1234567890123', phone: '1' })).status).toBe(200);
    expect((await call('patch', '/settings', { taxRate: 0, taxId: '1234567890123', phone: '2' })).status).toBe(200);
    const rows = await audits();
    expect(rows).toHaveLength(1);
    expect(rows[0]).toMatchObject({ action: 'settings.update', entity: 'settings', ...by(), after: { taxRate: 0, taxId: '1234567890123' } });
    expect(Object.keys(rows[0].before as object).sort()).toEqual(['taxId', 'taxRate']);
  });

  it('customer and mechanic deletes, once each, by id only', async () => {
    await t.admin.query(`UPDATE mechanics SET credit_balance = 0 WHERE tenant_id = $1 AND id = $2`, [TENANT, mechanic]);
    for (let i = 0; i < 2; i++) {
      expect((await call('delete', `/customers/${customer}`)).status).toBe(200);
      expect((await call('delete', `/mechanics/${mechanic}`)).status).toBe(200);
    }
    const rows = await audits();
    expect(rows).toEqual([
      { action: 'customer.delete', entity: 'customer', entity_id: customer, ...by(), before: null, after: null },
      { action: 'mechanic.delete', entity: 'mechanic', entity_id: mechanic, ...by(), before: null, after: null },
    ]);
  });

  it('no name, phone or free text of a customer reaches the log', async () => {
    const saleId = await sell();
    await call('post', '/returns', { saleId, refundMethod: 'เงินสด', reason: 'ลูกค้าลับ', items: [{ productId: product, name: 'Pad', qty: 1, price: '1000.00', originalQty: 2 }] });
    await call('post', '/shifts/current/entries', { type: 'out', amount: '1.00', note: 'ลูกค้าลับ' });
    await call('patch', `/mechanics/${mechanic}`, { creditLimit: '1.00', name: 'ช่างลับ 2' });
    await call('delete', `/customers/${customer}`);
    const rows = await audits();
    expect(rows).toHaveLength(4);
    expect(JSON.stringify(rows)).not.toMatch(/ลับ/);
  });

  it('the change is undone when its audit row cannot be written', async () => {
    await t.admin.query(`REVOKE INSERT ON audit_log FROM pos_app`);
    try {
      expect((await call('patch', `/products/${product}`, { price: '1.00' })).status).toBe(500);
      expect((await call('post', '/shifts/current/entries', { type: 'in', amount: '5.00', note: '' })).status).toBe(500);
    } finally {
      await t.admin.query(`GRANT INSERT ON audit_log TO pos_app`);
    }
    const [now] = await t.admin.query(
      `SELECT (SELECT price FROM products WHERE tenant_id = $1::uuid AND id = $2) AS price,
              (SELECT count(*)::int FROM drawer_entries WHERE tenant_id = $1::uuid) AS entries`,
      [TENANT, product],
    );
    expect(now).toEqual({ price: '1000.00', entries: 0 });
  });
});
