import { randomUUID } from 'node:crypto';
import { isDeepStrictEqual } from 'node:util';
import type { INestApplication } from '@nestjs/common';
import * as fc from 'fast-check';
import type { Redis } from 'ioredis';
import request from 'supertest';
import type { DataSource } from 'typeorm';
import { checkBooks, isAlarming } from '../src/books/books-check.js';
import {
  accessToken,
  createTestApp,
  resetTenant,
  seedCustomer,
  seedMechanic,
  seedOpenShift,
  seedProduct,
} from './support/fixture.js';

// Random batches of sales, returns, voids, payments and stock changes, each batch sent at
// once, some of them twice with one Idempotency-Key. Then the books must balance: every
// stored total equals the sum of its documents, in SQL, whatever the order was.
//
// One seed, so a red run is red again. More of them:
//   FC_SEED=$RANDOM FC_RUNS=200 pnpm test:e2e random-traffic
const SEED = Number(process.env.FC_SEED ?? 20261229);
const RUNS = Number(process.env.FC_RUNS ?? 12);

const TENANT = '7c000000-0000-4000-8000-00000000000c';
const MECHANIC_CREDIT = 'เครดิตช่าง';
const OFF_THE_TAB = 'หักจากเครดิต';
const CASH = 'เงินสด';
const STOCK = 12;
/** High, so that no `GREATEST(0, …)` ever hides a wrong amount. */
const TAB = 100_000;
const priceOf = (part: number) => 37.5 + part;

const part = fc.nat({ max: 2 });
const twice = fc.boolean();
const operation = fc.oneof(
  {
    weight: 5,
    arbitrary: fc.record({
      kind: fc.constant('sale' as const),
      lines: fc.uniqueArray(fc.record({ part, qty: fc.integer({ min: 1, max: 4 }) }), {
        minLength: 1, maxLength: 3, selector: (l) => l.part,
      }),
      discount: fc.constantFrom(0, 7, 13),
      onCredit: fc.boolean(),
      member: fc.boolean(),
      twice,
    }),
  },
  {
    weight: 4,
    arbitrary: fc.record({
      kind: fc.constant('return' as const),
      bill: fc.nat({ max: 20 }),
      line: fc.nat({ max: 2 }),
      qty: fc.integer({ min: 1, max: 4 }),
      offTheTab: fc.boolean(),
      twice,
    }),
  },
  { weight: 2, arbitrary: fc.record({ kind: fc.constant('void' as const), bill: fc.nat({ max: 20 }) }) },
  {
    weight: 2,
    arbitrary: fc.record({ kind: fc.constant('payment' as const), baht: fc.integer({ min: 1, max: 50 }), twice }),
  },
  {
    weight: 1,
    arbitrary: fc.record({ kind: fc.constant('adjust' as const), part, delta: fc.integer({ min: 1, max: 5 }) }),
  },
  {
    weight: 1,
    arbitrary: fc.record({ kind: fc.constant('delivery' as const), part, qty: fc.integer({ min: 1, max: 5 }) }),
  },
);
type Operation = typeof operation extends fc.Arbitrary<infer T> ? T : never;
const batches = fc.array(fc.array(operation, { minLength: 2, maxLength: 8 }), { minLength: 3, maxLength: 6 });

/** Each finds the rows that do not add up. A void leaves no credit note, so it counts as 0 sold. */
const BOOKS: Record<string, string> = {
  'stock is the opening stock plus its movements': `
    SELECT p.part_no, p.stock, sum(m.delta) FROM products p
      LEFT JOIN movements m ON m.tenant_id = p.tenant_id AND m.product_id = p.id
     WHERE p.tenant_id = $1::uuid GROUP BY p.part_no, p.stock
    HAVING p.stock <> ${STOCK} + coalesce(sum(m.delta), 0)`,
  'a bill gives back no more money than it took, and all of it when it came back whole': `
    SELECT s.receipt_no, s.total, sum(r.refund_total) FROM sales s
      JOIN returns r ON r.tenant_id = s.tenant_id AND r.sale_id = s.id
     WHERE s.tenant_id = $1::uuid GROUP BY s.receipt_no, s.total, s.voided
    HAVING sum(r.refund_total) > s.total OR (s.voided AND sum(r.refund_total) <> s.total)`,
  'no more pieces come back than were sold': `
    WITH sold AS (SELECT sale_id, product_id, sum(qty) AS n FROM sale_items WHERE tenant_id = $1::uuid GROUP BY 1, 2),
         back AS (SELECT r.sale_id, i.product_id, sum(i.qty) AS n FROM return_items i
                    JOIN returns r ON r.tenant_id = i.tenant_id AND r.id = i.return_id
                   WHERE i.tenant_id = $1::uuid GROUP BY 1, 2)
    SELECT * FROM back LEFT JOIN sold USING (sale_id, product_id) WHERE back.n > coalesce(sold.n, 0)`,
  "a customer's spend is their bills less their credit notes, and the points follow, floored per bill": `
    WITH books AS (
      SELECT coalesce(sum(total - given_back), 0) AS spend,
             coalesce(sum(points_granted - floor(points_granted * given_back / total)), 0) AS points
        FROM standing WHERE customer_id IS NOT NULL)
    SELECT c.total_spend, c.points, books.* FROM customers c, books
     WHERE c.tenant_id = $1::uuid AND (c.total_spend, c.points) IS DISTINCT FROM (books.spend, books.points)`,
  "a mechanic's tab is the credit bills less payments and what was taken off it": `
    WITH books AS (
      SELECT ${TAB} + (SELECT coalesce(sum(total), 0) FROM standing WHERE payment_method = '${MECHANIC_CREDIT}')
             - (SELECT coalesce(sum(amount), 0) FROM credit_payments WHERE tenant_id = $1::uuid)
             - (SELECT coalesce(sum(refund_total), 0) FROM returns
                 WHERE tenant_id = $1::uuid AND refund_method = '${OFF_THE_TAB}') AS tab)
    SELECT m.credit_balance, books.tab FROM mechanics m, books
     WHERE m.tenant_id = $1::uuid AND m.credit_balance <> books.tab`,
  "a mechanic's sales are their bills less their credit notes": `
    WITH books AS (
      SELECT coalesce(sum(total - given_back), 0) AS sales FROM standing WHERE mechanic_id IS NOT NULL)
    SELECT m.total_sales, books.sales FROM mechanics m, books
     WHERE m.tenant_id = $1::uuid AND m.total_sales <> books.sales`,
};
/** The bills that were not voided by hand, each with what its credit notes gave back. */
const STANDING = `standing AS (
  SELECT s.*, coalesce(r.given_back, 0) AS given_back FROM sales s
    LEFT JOIN (SELECT sale_id, sum(refund_total) AS given_back FROM returns
                WHERE tenant_id = $1::uuid GROUP BY 1) r ON r.sale_id = s.id
   WHERE s.tenant_id = $1::uuid AND NOT (s.voided AND r.sale_id IS NULL))`;

describe('the books balance after random traffic (e2e)', () => {
  let app: INestApplication;
  let admin: DataSource;
  let cache: Redis;

  beforeAll(async () => {
    ({ app, admin, cache } = await createTestApp());
  });
  afterAll(async () => {
    await resetTenant(admin, TENANT, { cache });
    await admin.query(`DELETE FROM tenants WHERE id = $1::uuid`, [TENANT]);
    await app?.close();
  });

  it(`seed ${SEED}, ${RUNS} runs`, async () => {
    const accepted = { sale: 0, return: 0, void: 0, payment: 0, adjust: 0, delivery: 0 };

    await fc.assert(
      fc.asyncProperty(batches, async (traffic) => {
        const fixture = await resetTenant(admin, TENANT, { cache });
        // The rate limit of a demo shop is not what is under test.
        await admin.query(`UPDATE tenants SET plan = 'loadtest' WHERE id = $1::uuid`, [TENANT]);
        const parts = [randomUUID(), randomUUID(), randomUUID()];
        for (const [i, id] of parts.entries()) {
          await seedProduct(admin, TENANT, {
            id, partNo: `P${i}`, name: `p${i}`, price: priceOf(i), cost: 20, stock: STOCK,
          });
        }
        const customer = await seedCustomer(admin, TENANT, { id: randomUUID(), code: 'C', name: 'c' });
        const mechanic = await seedMechanic(admin, TENANT, {
          id: randomUUID(), code: 'M', name: 'm', creditLimit: 9_999_999, creditBalance: TAB,
        });
        await seedOpenShift(admin, TENANT, fixture.posDeviceId);
        const token = accessToken({
          tenantId: TENANT,
          userId: fixture.userId,
          role: 'owner',
          deviceId: fixture.posDeviceId,
          deviceRole: 'pos',
        });
        const post = (path: string, body: object, key: string = randomUUID()) =>
          request(app.getHttpServer())
            .post(`/api/v1${path}`)
            .set('Authorization', `Bearer ${token}`)
            .set('Idempotency-Key', key)
            .send(body);

        const bills: { id: string; onCredit: boolean; items: { qty: number }[] }[] = [];
        const item = (i: number, qty: number, lineNo = 1) => ({
          lineNo, productId: parts[i], partNo: `P${i}`, name: `p${i}`, qty, price: priceOf(i).toFixed(2),
        });

        /** What the operation asks for; null when there is no bill yet to ask it about. */
        const requestFor = async (op: Operation): Promise<[path: string, body: object] | null> => {
          if (op.kind === 'sale') {
            const subtotal = op.lines.reduce((sum, l) => sum + priceOf(l.part) * l.qty, 0);
            return ['/sales', {
              id: randomUUID(),
              subtotal: subtotal.toFixed(2),
              discount: op.discount.toFixed(2),
              total: (subtotal - op.discount).toFixed(2),
              paymentMethod: op.onCredit ? MECHANIC_CREDIT : CASH,
              customerId: op.member ? customer : null,
              mechanicId: op.onCredit ? mechanic : null,
              items: op.lines.map((l, i) => item(l.part, l.qty, i + 1)),
            }];
          }
          if (op.kind === 'payment') {
            return [`/mechanics/${mechanic}/credit-payments`, { amount: op.baht.toFixed(2), paymentMethod: CASH }];
          }
          if (op.kind === 'adjust') {
            return [`/products/${parts[op.part]}/adjust-stock`, { delta: op.delta, type: 'adjustment-in' }];
          }
          if (op.kind === 'delivery') {
            const po = await post('/purchase-orders', {
              supplier: 's', items: [{ partNo: `P${op.part}`, name: 'x', qty: op.qty, cost: '21.00' }],
            });
            return [`/purchase-orders/${po.body.data.id}/receive`, {}];
          }
          if (bills.length === 0) return null;
          const bill = bills[op.bill % bills.length]!;
          if (op.kind === 'void') return [`/sales/${bill.id}/void`, { reason: 'x' }];
          const line = bill.items[op.line % bill.items.length]!;
          return ['/returns', {
            saleId: bill.id,
            refundMethod: op.offTheTab && bill.onCredit ? OFF_THE_TAB : CASH,
            reason: 'x',
            items: [{ ...line, qty: Math.min(op.qty, line.qty) }],
          }];
        };

        const faults: string[] = [];
        const run = async (op: Operation) => {
          const asked = await requestFor(op);
          if (!asked) return;
          const [path, body] = asked;
          const key = randomUUID();
          const sends = 'twice' in op && op.twice ? 2 : 1;
          const answers = await Promise.all(Array.from({ length: sends }, () => post(path, body, key)));
          faults.push(...answers.filter((r) => r.status >= 500).map((r) => `${path} ${r.status} ${r.text}`));
          const passed = answers.filter((r) => r.status < 300);
          if (passed.length === 0) return;
          // A replay comes back from `jsonb`, with its keys in another order.
          if (!passed.every((r) => isDeepStrictEqual(r.body, passed[0]!.body))) {
            faults.push(`${path}: one key, two answers`);
          }
          accepted[op.kind]++;
          if (op.kind === 'sale') bills.push({ ...(body as (typeof bills)[number]), onCredit: op.onCredit });
        };
        for (const batch of traffic) await Promise.all(batch.map(run));
        expect(faults).toEqual([]);

        for (const [rule, sql] of Object.entries(BOOKS)) {
          const query = sql.includes('standing')
            ? `WITH ${STANDING}, ${sql.trim().replace(/^WITH /, '')}`
            : sql;
          expect(await admin.query(query, [TENANT]), rule).toEqual([]);
        }
        // The nightly check (src/books), written apart from the rules above, must agree with them.
        // It knows of one thing only: the tab this shop starts with, which no bill explains.
        const nightly = await admin.transaction(async (manager) => {
          await manager.query(`SET LOCAL ROLE pos_app`);
          await manager.query(`SELECT set_config('app.tenant_id', $1, true)`, [TENANT]);
          return checkBooks(manager);
        });
        expect(nightly.filter(isAlarming)).toEqual([
          { check: '13 mechanic owes other than his bills say', count: 1, off: TAB.toFixed(2) },
        ]);
      }),
      { seed: SEED, numRuns: RUNS, endOnFailure: true },
    );

    // Nothing above says anything if every request was refused.
    for (const [kind, n] of Object.entries(accepted)) expect(n, kind).toBeGreaterThan(0);
  }, 600_000);
});
