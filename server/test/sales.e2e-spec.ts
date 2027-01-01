import type { INestApplication } from '@nestjs/common';
import request, { type Response } from 'supertest';
import type { DataSource } from 'typeorm';
import {
  accessToken,
  clearTenantCache,
  createTestApp,
  resetTenant,
  seedMechanic,
  seedOpenShift,
  seedProduct,
  type TenantFixture,
} from './support/fixture.js';
import { testId, UUID_V7 } from './support/test-ids.js';

// #20 acceptance suite. Every stock case in `frontend/test/sales_repository_test.dart`
// is reproduced here at the HTTP seam, with the Thai assertions verbatim, plus the
// concurrency the Dart version cannot have (one machine, one process).
const TENANT = 'eeeeeeee-5555-4555-8555-eeeeeeeeeeee';
// The manager PIN a void asks for — this suite needs one only for the voided-retry case.
const PIN = '7315';

interface Line {
  productId: string;
  name: string;
  qty: number;
  price: string;
  partNo?: string;
  nameTH?: string;
}

describe('POST /sales (e2e)', () => {
  let app: INestApplication;
  let admin: DataSource;
  let cache: import('ioredis').Redis;
  let fixture: TenantFixture;
  let posToken: string;
  let backofficeToken: string;
  let saleSeq = 0;

  /** A bill body whose totals are consistent with its lines. */
  const bill = (lines: Line[], overrides: Record<string, unknown> = {}) => {
    const subtotal = lines.reduce((s, l) => s + l.qty * Number(l.price), 0);
    return {
      id: testId(`s-test-${++saleSeq}-${Date.now()}`),
      subtotal: subtotal.toFixed(2),
      discount: '0.00',
      total: subtotal.toFixed(2),
      paymentMethod: 'เงินสด',
      items: lines.map((l, i) => ({ lineNo: i + 1, ...l })),
      ...overrides,
    };
  };

  const post = (body: unknown, opts: { key?: string; token?: string } = {}) =>
    request(app.getHttpServer())
      .post('/api/v1/sales')
      .set('Authorization', `Bearer ${opts.token ?? posToken}`)
      .set('Idempotency-Key', opts.key ?? `k-${Math.random()}`)
      .send(body as object);

  const stockOf = async (id: string): Promise<number> => {
    const rows = await admin.query(
      `SELECT stock FROM products WHERE tenant_id = $1::uuid AND id = $2`,
      [TENANT, id],
    );
    return rows[0].stock as number;
  };

  const saleCount = async (): Promise<number> => {
    const rows = await admin.query(
      `SELECT count(*)::int AS n FROM sales WHERE tenant_id = $1::uuid`,
      [TENANT],
    );
    return rows[0].n as number;
  };

  beforeAll(async () => {
    ({ app, admin, cache } = await createTestApp());
  });

  beforeEach(async () => {
    fixture = await resetTenant(admin, TENANT, { posDeviceNo: 3, pin: PIN, cache });
    posToken = accessToken({
      tenantId: TENANT,
      userId: fixture.userId,
      role: 'owner',
      deviceId: fixture.posDeviceId,
      deviceRole: 'pos',
    });
    backofficeToken = accessToken({
      tenantId: TENANT,
      userId: fixture.userId,
      role: 'owner',
      deviceId: fixture.backofficeDeviceId,
      deviceRole: 'backoffice',
    });
    await seedProduct(admin, TENANT, {
      id: testId('p1'),
      partNo: 'HN-15412-KVB',
      name: 'Oil Filter',
      nameTH: 'กรองน้ำมันเครื่อง',
      price: 85,
      cost: 50,
      stock: 48,
    });
    await seedProduct(admin, TENANT, {
      id: testId('p8'),
      partNo: 'PK-STD',
      name: 'Piston Kit STD',
      nameTH: 'ชุดลูกสูบ',
      price: 3200,
      cost: 2400,
      stock: 5,
    });
    // No open drawer, no sale (owner's decision, 2026-09-13). The cases that are
    // about the refusal remove it again.
    await seedOpenShift(admin, TENANT, fixture.posDeviceId, { userId: fixture.userId });
  });

  const closeShift = async () => {
    const res = await request(app.getHttpServer())
      .post('/api/v1/shifts/close')
      .set('Authorization', `Bearer ${posToken}`)
      .set('Idempotency-Key', `k-close-${Math.random()}`)
      .send({ physicalCash: '0.00' });
    expect(res.status).toBe(200);
  };

  afterAll(async () => {
    await resetTenant(admin, TENANT);
    await admin.query(`DELETE FROM tenants WHERE id = $1::uuid`, [TENANT]);
    await app.close();
  });

  it('rings up a bill: receipt number, points, and the new stock of every line', async () => {
    const res = await post(
      bill([{ productId: testId('p1'), name: 'Oil Filter', qty: 3, price: '85.00', partNo: 'HN-15412-KVB' }]),
    );

    expect(res.status).toBe(201);
    expect(res.body.status).toBe('success');
    expect(res.body.data.receiptNo).toMatch(/^RC03-\d{4}-\d{2}-0001$/);
    expect(res.body.data.total).toBe('255.00');
    // floor(255/10) — computed server-side from the persisted total.
    expect(res.body.data.pointsGranted).toBe(25);
    expect(res.body.data.products).toEqual([{ id: testId('p1'), stock: 45 }]);
    expect(res.body.data).not.toHaveProperty('offlineOk');

    expect(await stockOf(testId('p1'))).toBe(45);
    const items = await admin.query(
      `SELECT line_no, product_id, part_no, qty, price, cost_at_sale
         FROM sale_items WHERE tenant_id = $1::uuid AND sale_id = $2`,
      [TENANT, res.body.data.id],
    );
    expect(items).toHaveLength(1);
    expect(items[0].part_no).toBe('HN-15412-KVB');
    expect(items[0].qty).toBe(3);
    // ADR-0008: the cost as it stood inside the transaction, not today's cost.
    expect(Number(items[0].cost_at_sale)).toBe(50);
  });

  it('writes one movement row per product, referencing the bill', async () => {
    const res = await post(
      bill([{ productId: testId('p1'), name: 'Oil Filter', qty: 2, price: '85.00' }]),
    );
    const rows = await admin.query(
      `SELECT product_id, delta, type, stock_after, ref_id
         FROM movements WHERE tenant_id = $1::uuid AND ref_id = $2`,
      [TENANT, res.body.data.id],
    );
    expect(rows).toEqual([
      {
        product_id: testId('p1'),
        delta: -2,
        type: 'sale',
        stock_after: 46,
        ref_id: res.body.data.id,
      },
    ]);
  });

  // #82. Four things `POST /sales` writes and did not answer with, so the client's
  // cache had nowhere honest to get them and ADR-0010 §3 left the rows stale. The
  // mechanic's totals are the fourth and live in `sales-ledger.e2e-spec.ts`, next to
  // the ledger rules they belong to.
  describe('the write-through fields (#82)', () => {
    const openShift = async (startingCash = '1000.00'): Promise<string> => {
      const res = await request(app.getHttpServer())
        .post('/api/v1/shifts/open')
        .set('Authorization', `Bearer ${posToken}`)
        .set('Idempotency-Key', `k-shift-${Math.random()}`)
        .send({ startingCash });
      expect(res.status).toBe(200);
      return res.body.data.id as string;
    };

    const twoLines = () => [
      { productId: testId('p1'), name: 'Oil Filter', qty: 3, price: '85.00' },
      { productId: testId('p8'), name: 'Piston Kit STD', qty: 1, price: '3200.00' },
    ];

    it('answers the shift it stamped on the bill', async () => {
      const shiftId = await openShift();
      const res = await post(bill(twoLines()));

      expect(res.status).toBe(201);
      expect(res.body.data.shiftId).toBe(shiftId);
      const rows = await admin.query(
        `SELECT shift_id FROM sales WHERE tenant_id = $1::uuid AND id = $2`,
        [TENANT, res.body.data.id],
      );
      expect(rows[0].shift_id).toBe(shiftId);
    });

    it('a replay still answers once the drawer the bill went into has closed', async () => {
      // The refusal is for NEW money only. A retry of a bill committed while the
      // drawer was open — by either replay path — must answer the original, or the
      // counter reads the 409 as "it didn't go through" and rings the bill up again.
      const shiftId = await openShift();
      const body = bill(twoLines());
      const key = `k-replay-closed-${Date.now()}`;
      const first = await post(body, { key });
      expect(first.status).toBe(201);
      await closeShift();

      const sameKey = await post(body, { key });
      expect(sameKey.status).toBe(201);
      expect(sameKey.body).toEqual(first.body);

      const sameId = await post(body, { key: `k-fresh-${Date.now()}` });
      expect(sameId.status).toBe(201);
      expect(sameId.body).toEqual(first.body);
      expect(sameId.body.data.shiftId).toBe(shiftId);

      expect(await saleCount()).toBe(1);
      expect(await stockOf(testId('p1'))).toBe(45);
    });

    it('answers `cost_at_sale` per line, from the locked read (ADR-0008)', async () => {
      const res = await post(bill(twoLines()));

      expect(res.status).toBe(201);
      expect(res.body.data.items).toEqual([
        { lineNo: 1, productId: testId('p1'), costAtSale: '50.00' },
        { lineNo: 2, productId: testId('p8'), costAtSale: '2400.00' },
      ]);

      // The answer is the row, not today's catalogue cost: move `products.cost` the
      // way a weighted-average PO receive would and the stored line must not follow.
      await admin.query(
        `UPDATE products SET cost = 999 WHERE tenant_id = $1::uuid AND id = '${testId('p1')}'`,
        [TENANT],
      );
      const stored = await admin.query(
        `SELECT cost_at_sale FROM sale_items
          WHERE tenant_id = $1::uuid AND sale_id = $2 AND line_no = 1`,
        [TENANT, res.body.data.id],
      );
      expect(Number(stored[0].cost_at_sale)).toBe(50);
    });

    it('answers the movement rows it wrote, matching the ledger', async () => {
      const res = await post(bill(twoLines()));
      expect(res.status).toBe(201);

      const movements = res.body.data.movements as Record<string, unknown>[];
      expect(movements).toHaveLength(2);
      expect(movements[0]).toEqual({
        id: expect.stringMatching(UUID_V7) as unknown,
        productId: testId('p1'),
        partNo: 'HN-15412-KVB',
        name: 'Oil Filter',
        delta: -3,
        // 🔴 A sale is `'sale'`; a credit note is `'return'` and a void `'void'`
        // (migration `1788652800003`). Reports group by this column.
        type: 'sale',
        note: null,
        stockAfter: 45,
        date: expect.any(String) as unknown,
      });
      expect(movements[1]).toMatchObject({
        productId: testId('p8'),
        delta: -1,
        type: 'sale',
        stockAfter: 4,
      });

      const rows = await admin.query(
        `SELECT id, product_id, delta, type, note, stock_after, date
           FROM movements WHERE tenant_id = $1::uuid AND ref_id = $2`,
        [TENANT, res.body.data.id],
      );
      expect(new Set(rows.map((r: { id: string }) => r.id))).toEqual(
        new Set(movements.map((m) => m.id)),
      );
      const p1 = rows.find(
        (r: { product_id: string }) => r.product_id === testId('p1'),
      ) as { date: Date };
      expect(p1.date.toISOString()).toBe(movements[0].date);
    });

    it('a replayed bill answers the identical body, new fields included', async () => {
      await openShift();
      const body = bill(twoLines());
      const first = await post(body);
      expect(first.status).toBe(201);
      expect(first.body.data.shiftId).not.toBeNull();

      // The `existingSale` path: a retry that lost its `Idempotency-Key`. Every field
      // widened above has to come back off the stored rows, in the same order — the
      // replay is where a widened response silently diverges, and `shiftId` in
      // particular was null here until the SELECT learned to read it.
      const replay = await post(body, { key: `k-fresh-${Date.now()}` });
      expect(replay.status).toBe(201);
      expect(replay.body).toEqual(first.body);

      expect(await saleCount()).toBe(1);
      expect(await stockOf(testId('p1'))).toBe(45);
      expect(await stockOf(testId('p8'))).toBe(4);
    });

    it('an idempotency-key replay answers the identical body, new fields included', async () => {
      await openShift();
      const body = bill(twoLines());
      const key = `k-same-${Date.now()}`;
      const first = await post(body, { key });
      expect(first.status).toBe(201);

      // The other replay path: the stored `response_body` round-trips through `jsonb`,
      // which is where a `null` note or a date string would quietly change shape.
      const replay = await post(body, { key });
      expect(replay.status).toBe(201);
      expect(replay.body).toEqual(first.body);
      expect(await saleCount()).toBe(1);
    });
  });

  it('refuses a bill on any payment method when no drawer is open, and writes nothing', async () => {
    // Owner's decision, 2026-09-13: money is only taken while this device's drawer is
    // open. Uniform across methods — a transfer or a tab is still takings the closing
    // report has to see.
    await admin.query(`DELETE FROM shifts WHERE tenant_id = $1::uuid`, [TENANT]);
    await seedMechanic(admin, TENANT, {
      id: testId('m1'),
      code: 'M001',
      name: 'ช่างสมชาย',
      creditLimit: 100000,
      creditBalance: 100,
    });
    const line = [{ productId: testId('p1'), name: 'Oil Filter', qty: 2, price: '85.00' }];
    const attempts: { body: object; key: string }[] = [];
    for (const paymentMethod of ['เงินสด', 'โอน/QR', 'เครดิตช่าง']) {
      const attempt = {
        body: bill(line, { paymentMethod, mechanicId: testId('m1') }),
        key: `k-noshift-${saleSeq}-${Date.now()}`,
      };
      attempts.push(attempt);
      const res = await post(attempt.body, { key: attempt.key });
      expect(res.status).toBe(409);
      expect(res.body.error.code).toBe('NO_OPEN_SHIFT');
      expect(res.body.error.message).toBe('No open shift');
    }

    expect(await saleCount()).toBe(0);
    expect(await stockOf(testId('p1'))).toBe(48);
    const written = await admin.query(
      `SELECT (SELECT count(*)::int FROM sale_items WHERE tenant_id = $1::uuid) AS items,
              (SELECT count(*)::int FROM movements WHERE tenant_id = $1::uuid) AS movements,
              (SELECT count(*)::int FROM doc_counters WHERE tenant_id = $1::uuid) AS counters,
              (SELECT count(*)::int FROM idempotency_keys WHERE tenant_id = $1::uuid) AS claims`,
      [TENANT],
    );
    // No RC number consumed, and the key's claim rolled back with the bill.
    expect(written[0]).toEqual({ items: 0, movements: 0, counters: 0, claims: 0 });
    const mechanic = await admin.query(
      `SELECT credit_balance, total_sales FROM mechanics WHERE tenant_id = $1::uuid AND id = '${testId('m1')}'`,
      [TENANT],
    );
    expect(mechanic[0]).toEqual({ credit_balance: '100.00', total_sales: '0.00' });

    // Open the drawer and the same key goes through: the refusal left nothing behind
    // that would turn the counter's retry into IDEMPOTENCY_KEY_REUSED.
    await seedOpenShift(admin, TENANT, fixture.posDeviceId);
    const retry = await post(attempts[0].body, { key: attempts[0].key });
    expect(retry.status).toBe(201);
    expect(retry.body.data.receiptNo).toMatch(/-0001$/);
  });

  it('refuses a bill once the drawer is closed', async () => {
    await closeShift();
    const res = await post(
      bill([{ productId: testId('p1'), name: 'Oil Filter', qty: 1, price: '85.00' }]),
    );
    expect(res.status).toBe(409);
    expect(res.body.error.code).toBe('NO_OPEN_SHIFT');
    expect(await saleCount()).toBe(0);
    expect(await stockOf(testId('p1'))).toBe(48);
  });

  it('a bill in flight when the drawer closes is refused, not stamped onto the counted shift', async () => {
    // `requireOpenShiftIdFor` reads the drawer `FOR SHARE`. A close in progress holds
    // `FOR UPDATE` on it, so the bill waits; once the close commits, the bill re-reads
    // the row, finds `closed_at` set, and is refused. A plain read would have seen the
    // drawer open and committed the bill into a shift whose cash was already counted.
    const closer = admin.createQueryRunner();
    await closer.connect();
    try {
      await closer.startTransaction();
      await closer.query(
        `SELECT id FROM shifts WHERE tenant_id = $1::uuid AND is_active FOR UPDATE`,
        [TENANT],
      );

      const inFlight = post(
        bill([{ productId: testId('p1'), name: 'Oil Filter', qty: 1, price: '85.00' }]),
      ).then((r) => r);

      // Wait until the bill is actually blocked on the drawer row, not merely sent.
      const deadline = Date.now() + 10_000;
      for (;;) {
        const waiting = await admin.query(
          `SELECT count(*)::int AS n FROM pg_stat_activity
            WHERE usename = 'pos_app' AND wait_event_type = 'Lock'
              AND query ILIKE '%FROM shifts%FOR SHARE%'`,
        );
        if (waiting[0].n > 0) break;
        if (Date.now() > deadline) throw new Error('the bill never blocked on the drawer');
        await new Promise((resolve) => setTimeout(resolve, 50));
      }

      await closer.query(
        `UPDATE shifts SET closed_at = now(), physical_cash = 0
          WHERE tenant_id = $1::uuid AND is_active`,
        [TENANT],
      );
      await closer.commitTransaction();

      const res = await inFlight;
      expect(res.status).toBe(409);
      expect(res.body.error.code).toBe('NO_OPEN_SHIFT');
      expect(await saleCount()).toBe(0);
      expect(await stockOf(testId('p1'))).toBe(48);
    } finally {
      if (closer.isTransactionActive) await closer.rollbackTransaction();
      await closer.release();
    }
  });

  it('insufficient stock: the verbatim Thai message, and nothing is written', async () => {
    // The Dart case: p8 has stock 5, the bill wants 6.
    const res = await post(
      bill([{ productId: testId('p8'), name: 'Piston Kit STD', qty: 6, price: '3200.00' }]),
    );

    expect(res.status).toBe(409);
    expect(res.body.error.code).toBe('INSUFFICIENT_STOCK');
    expect(res.body.error.message).toBe(
      'สต็อกไม่พอ:\nPiston Kit STD: สต็อก 5 แต่ต้องการ 6',
    );
    expect(res.body.error.details).toEqual([
      { productId: testId('p8'), stock: 5, requested: 6 },
    ]);
    expect(await stockOf(testId('p8'))).toBe(5);
    expect(await saleCount()).toBe(0);
  });

  it('a missing product: ไม่พบในสต็อก, and nothing is written', async () => {
    const res = await post(bill([{ productId: testId('NOPE'), name: 'Ghost', qty: 1, price: '10.00' }]));

    expect(res.status).toBe(409);
    expect(res.body.error.code).toBe('INSUFFICIENT_STOCK');
    expect(res.body.error.message).toBe('สต็อกไม่พอ:\nGhost: ไม่พบในสต็อก');
    expect(await saleCount()).toBe(0);
  });

  it('three short lines come back as three Thai lines in ONE response', async () => {
    await seedProduct(admin, TENANT, {
      id: testId('p2'),
      partNo: 'BP-1234',
      name: 'Front Brake Pad',
      price: 750,
      cost: 500,
      stock: 1,
    });
    const res = await post(
      bill([
        { productId: testId('p8'), name: 'Piston Kit STD', qty: 6, price: '3200.00' },
        { productId: testId('p2'), name: 'Front Brake Pad', qty: 2, price: '750.00' },
        { productId: testId('NOPE'), name: 'Ghost', qty: 1, price: '10.00' },
      ]),
    );

    expect(res.status).toBe(409);
    // One response, every failing line, in the order they were typed — staff must
    // not have to re-submit the bill once per missing item to find out what is short.
    expect(res.body.error.message).toBe(
      'สต็อกไม่พอ:\n' +
        'Piston Kit STD: สต็อก 5 แต่ต้องการ 6\n' +
        'Front Brake Pad: สต็อก 1 แต่ต้องการ 2\n' +
        'Ghost: ไม่พบในสต็อก',
    );
  });

  it('tells a missing product apart from a short one in that same response', async () => {
    const res = await post(
      bill([
        { productId: testId('p8'), name: 'Piston Kit STD', qty: 99, price: '3200.00' },
        { productId: testId('GONE'), name: 'ของที่ไม่มี', qty: 1, price: '5.00' },
      ]),
    );
    const lines = res.body.error.message.split('\n');
    expect(lines[1]).toBe('Piston Kit STD: สต็อก 5 แต่ต้องการ 99');
    expect(lines[2]).toBe('ของที่ไม่มี: ไม่พบในสต็อก');
    expect(res.body.error.details).toEqual([
      { productId: testId('p8'), stock: 5, requested: 99 },
      { productId: testId('GONE'), stock: null, requested: 1 },
    ]);
  });

  it('a soft-deleted product reads as ไม่พบในสต็อก, not as a sellable row', async () => {
    await admin.query(
      `UPDATE products SET deleted_at = now() WHERE tenant_id = $1::uuid AND id = '${testId('p1')}'`,
      [TENANT],
    );
    const res = await post(bill([{ productId: testId('p1'), name: 'Oil Filter', qty: 1, price: '85.00' }]));
    expect(res.body.error.message).toBe('สต็อกไม่พอ:\nOil Filter: ไม่พบในสต็อก');
  });

  it('refuses a total more than 0.01 out, and keeps one within tolerance', async () => {
    const off = await post(
      bill([{ productId: testId('p1'), name: 'Oil Filter', qty: 2, price: '85.00' }], {
        subtotal: '170.00',
        total: '150.00',
      }),
    );
    expect(off.status).toBe(409);
    expect(off.body.error.code).toBe('TOTAL_MISMATCH');
    expect(off.body.error.message).toBe('ยอดเงินไม่ตรงกัน กรุณาทำรายการใหม่');
    expect(await stockOf(testId('p1'))).toBe(48);

    // One satang out — the rounding gap between Dart's double and Postgres NUMERIC.
    // Within tolerance the client's number is the one stored: the receipt is printed.
    const near = await post(
      bill([{ productId: testId('p1'), name: 'Oil Filter', qty: 2, price: '85.00' }], {
        subtotal: '170.00',
        total: '169.99',
      }),
    );
    expect(near.status).toBe(201);
    const rows = await admin.query(
      `SELECT total FROM sales WHERE tenant_id = $1::uuid AND id = $2`,
      [TENANT, near.body.data.id],
    );
    expect(Number(rows[0].total)).toBe(169.99);
    expect(near.body.data.pointsGranted).toBe(16);
  });

  it('a discount comes off the total and the points, and the three figures are checked with it', async () => {
    const discounted = (money: Record<string, string>) =>
      post(bill([{ productId: testId('p1'), name: 'Oil Filter', qty: 2, price: '85.00' }], money));

    for (const money of [
      // The discount is on the bill and was not taken off.
      { subtotal: '170.00', discount: '20.00', total: '170.00' },
      // The total is right, the sum above it is not.
      { subtotal: '190.00', discount: '20.00', total: '150.00' },
    ]) {
      const off = await discounted(money);
      expect([off.status, off.body.error.code]).toEqual([409, 'TOTAL_MISMATCH']);
    }
    expect(await stockOf(testId('p1'))).toBe(48);

    const sold = await discounted({ subtotal: '170.00', discount: '20.00', total: '150.00' });
    expect(sold.status).toBe(201);
    expect(sold.body.data).toMatchObject({ total: '150.00', pointsGranted: 15 });
    // One satang out in the sum: taken, like one in the total.
    expect((await discounted({ subtotal: '170.01', discount: '20.00', total: '150.00' })).status).toBe(201);
  });

  it('never compares a line price against the catalogue price', async () => {
    // Sold at 60 when the catalogue says 85: haggling is an ordinary day here.
    const res = await post(
      bill([{ productId: testId('p1'), name: 'Oil Filter', qty: 1, price: '60.00' }]),
    );
    expect(res.status).toBe(201);
    expect(res.body.data.total).toBe('60.00');
  });

  it('the same idempotency key five times creates one bill and deducts stock once', async () => {
    const body = bill([{ productId: testId('p1'), name: 'Oil Filter', qty: 2, price: '85.00' }]);
    const key = `k-five-${Date.now()}`;
    const responses = [];
    for (let i = 0; i < 5; i++) responses.push(await post(body, { key }));

    for (const res of responses) {
      expect(res.status).toBe(201);
      expect(res.body.data.receiptNo).toBe(responses[0].body.data.receiptNo);
    }
    expect(await saleCount()).toBe(1);
    expect(await stockOf(testId('p1'))).toBe(46);
  });

  it('200 concurrent bills against 50 units yield exactly 50 bills and zero stock', async () => {
    await seedProduct(admin, TENANT, {
      id: testId('hot'),
      partNo: 'HOT-1',
      name: 'Hot Part',
      price: 100,
      cost: 60,
      stock: 50,
    });

    const attempts = Array.from({ length: 200 }, () =>
      post(bill([{ productId: testId('hot'), name: 'Hot Part', qty: 1, price: '100.00' }])),
    );
    // `allSettled`, not `all`: a rejection would leave the other 199 requests still in
    // flight, writing rows into a tenant the next test's `resetTenant` is already
    // deleting — a foreign-key error in the fixture, pointing nowhere near the cause.
    const settled = await Promise.allSettled(attempts);
    const failed = settled.filter((r) => r.status === 'rejected');
    expect(failed).toEqual([]);
    const results = settled.map((r) => (r as PromiseFulfilledResult<Response>).value);

    const created = results.filter((r) => r.status === 201);
    const refused = results.filter((r) => r.status === 409);
    expect(created).toHaveLength(50);
    expect(refused).toHaveLength(150);
    for (const r of refused) expect(r.body.error.code).toBe('INSUFFICIENT_STOCK');

    expect(await stockOf(testId('hot'))).toBe(0);
    const rows = await admin.query(
      `SELECT count(*)::int AS n FROM sale_items
        WHERE tenant_id = $1::uuid AND product_id = '${testId('hot')}'`,
      [TENANT],
    );
    expect(rows[0].n).toBe(50);

    // Every winner got its own receipt number: no duplicates, no gaps.
    const numbers = created.map((r) => r.body.data.receiptNo);
    expect(new Set(numbers).size).toBe(50);
  }, 60_000);

  it('a bill listing the same product twice is one demand, not two', async () => {
    const res = await post(
      bill([
        { productId: testId('p8'), name: 'Piston Kit STD', qty: 3, price: '3200.00' },
        { productId: testId('p8'), name: 'Piston Kit STD', qty: 3, price: '3200.00' },
      ]),
    );
    // 3 + 3 against a stock of 5: the ordinary Thai message, not a 500 from the
    // second line underflowing after the first passed its own check.
    expect(res.status).toBe(409);
    expect(res.body.error.message).toBe(
      'สต็อกไม่พอ:\nPiston Kit STD: สต็อก 5 แต่ต้องการ 6',
    );
  });

  it('a backoffice device cannot sell', async () => {
    const res = await post(
      bill([{ productId: testId('p1'), name: 'Oil Filter', qty: 1, price: '85.00' }]),
      { token: backofficeToken },
    );
    expect(res.status).toBe(403);
    expect(res.body.error.code).toBe('DEVICE_ROLE_FORBIDDEN');
    expect(res.body.error.message).toBe('เครื่องนี้ขายของไม่ได้');
    expect(await saleCount()).toBe(0);
  });

  it('refuses an unauthenticated request, and one for a suspended shop', async () => {
    const anon = await request(app.getHttpServer())
      .post('/api/v1/sales')
      .set('Idempotency-Key', 'k-anon')
      .send(bill([{ productId: testId('p1'), name: 'Oil Filter', qty: 1, price: '85.00' }]));
    expect(anon.status).toBe(401);

    await admin.query(`UPDATE tenants SET status = 'suspended' WHERE id = $1::uuid`, [
      TENANT,
    ]);
    // The guard caches status for five minutes, so the suspension is invisible until
    // that key is gone. Dropping it is what makes this an assertion about the guard
    // rather than about Redis timing: without it the test has to accept a 201, and a
    // suspended shop quietly ringing up a real bill would pass.
    await clearTenantCache(cache, TENANT);

    const suspended = await post(
      bill([{ productId: testId('p1'), name: 'Oil Filter', qty: 1, price: '85.00' }]),
    );
    expect(suspended.status).toBe(403);
    expect(suspended.body.error.code).toBe('TENANT_SUSPENDED');
    expect(suspended.body.error.message).toBe('ร้านนี้ถูกระงับการใช้งาน');
    expect(await saleCount()).toBe(0);

    await admin.query(`UPDATE tenants SET status = 'active' WHERE id = $1::uuid`, [TENANT]);
    await clearTenantCache(cache, TENANT);
  });

  it('replays a bill whose id was already written, instead of a 500 on the key', async () => {
    const body = bill([{ productId: testId('p1'), name: 'Oil Filter', qty: 2, price: '85.00' }]);
    const first = await post(body);
    expect(first.status).toBe(201);

    // A retry that lost its Idempotency-Key: a page reload, an app restart. §3.1 makes
    // the client id a natural idempotency key, and a 500 here would send staff to ring
    // the same bill up a second time.
    const replay = await post(body, { key: `k-fresh-${Date.now()}` });
    expect(replay.status).toBe(201);
    expect(replay.body.data.receiptNo).toBe(first.body.data.receiptNo);
    expect(await saleCount()).toBe(1);
    expect(await stockOf(testId('p1'))).toBe(46);
  });

  it('one bill sent twice at the same moment under two keys: one sale, and the other is told its id is taken', async () => {
    const body = bill([{ productId: testId('p1'), name: 'Oil Filter', qty: 2, price: '85.00' }]);
    // Both are past the look for an existing bill before either can write: they wait for the part.
    const holder = admin.createQueryRunner();
    await holder.connect();
    try {
      await holder.startTransaction();
      await holder.query(`SELECT id FROM products WHERE tenant_id = $1::uuid AND id = $2 FOR UPDATE`, [TENANT, testId('p1')]);
      const both = Promise.all([post(body).then((r) => r), post(body).then((r) => r)]);
      await vi.waitFor(async () => {
        const [{ n }] = await admin.query(
          `SELECT count(*)::int AS n FROM pg_stat_activity
            WHERE usename = 'pos_app' AND wait_event_type = 'Lock' AND query LIKE '%FROM products%FOR UPDATE%'`,
        );
        expect(n).toBe(2);
      }, { timeout: 10_000, interval: 50 });
      await holder.commitTransaction();

      const [ok, taken] = (await both).sort((a, b) => a.status - b.status);
      expect([ok.status, taken.status, taken.body.error?.code]).toEqual([201, 409, 'SALE_ID_REUSED']);
    } finally {
      if (holder.isTransactionActive) await holder.rollbackTransaction();
      await holder.release();
    }
    expect(await saleCount()).toBe(1);
    expect(await stockOf(testId('p1'))).toBe(46);
  });

  it('refuses a retry of a bill that has since been voided', async () => {
    const body = bill([
      { productId: testId('p1'), name: 'Oil Filter', qty: 2, price: '85.00' },
    ]);
    const first = await post(body);
    expect(first.status).toBe(201);

    const voided = await request(app.getHttpServer())
      .post(`/api/v1/sales/${first.body.data.id}/void`)
      .set('Authorization', `Bearer ${posToken}`)
      .set('Idempotency-Key', `k-void-${Date.now()}`)
      .send({ reason: 'Mistake' });
    expect(voided.status).toBe(200);
    expect(await stockOf(testId('p1'))).toBe(48);

    // The replay above is safe because that bill still stands. This one does not:
    // a 201 here hands the counter a receipt number, a total and points for a bill
    // that was cancelled and whose stock is already back on the shelf.
    const retry = await post(body, { key: `k-after-void-${Date.now()}` });
    expect(retry.status).toBe(409);
    expect(retry.body.error.code).toBe('SALE_VOIDED');
    expect(retry.body.error.message).toBe('Bill already voided');

    // Refusing must cost nothing: no second bill, no second deduction.
    expect(await saleCount()).toBe(1);
    expect(await stockOf(testId('p1'))).toBe(48);
  });

  it('refuses a different bill wearing an id that is already taken', async () => {
    const first = await post(
      bill([{ productId: testId('p1'), name: 'Oil Filter', qty: 1, price: '85.00' }]),
    );
    const clash = await post(
      bill([{ productId: testId('p1'), name: 'Oil Filter', qty: 2, price: '85.00' }], {
        id: first.body.data.id,
      }),
      { key: `k-clash-${Date.now()}` },
    );
    expect(clash.status).toBe(409);
    expect(clash.body.error.code).toBe('SALE_ID_REUSED');
    expect(await stockOf(testId('p1'))).toBe(47);
  });

  it('refuses an unknown customer with a 400, not a 500 from the foreign key', async () => {
    const res = await post(
      bill([{ productId: testId('p1'), name: 'Oil Filter', qty: 1, price: '85.00' }], {
        customerId: testId('no-such-customer'),
        customerName: 'ไม่มีตัวตน',
      }),
    );
    expect(res.status).toBe(400);
    expect(await saleCount()).toBe(0);
  });

  it('rings up the other two real payment methods', async () => {
    const qr = await post(
      bill([{ productId: testId('p1'), name: 'Oil Filter', qty: 1, price: '85.00' }], {
        paymentMethod: 'โอน/QR',
      }),
    );
    expect(qr.status).toBe(201);

    const credit = await post(
      bill([{ productId: testId('p1'), name: 'Oil Filter', qty: 1, price: '85.00' }], {
        paymentMethod: 'เครดิตช่าง',
        mechanicId: await seedMechanic(admin, TENANT, { id: testId('m1'), code: 'M001', name: 'm', creditLimit: 1000 }),
      }),
    );
    expect(credit.status).toBe(201);
  });

  it('refuses an unknown paymentMethod, including a near-miss on เครดิตช่าง', async () => {
    // The actual bug this closes: one wrong character or a trailing space used to be
    // recorded verbatim as an unrecognised cash sale instead of a credit sale — no
    // CHECK constraint and no DTO validation caught it.
    for (const bad of ['เครดิตช่าง ', 'เครดิตชาง', 'โอน', 'บัตร', 'cash']) {
      const res = await post(
        bill([{ productId: testId('p1'), name: 'Oil Filter', qty: 1, price: '85.00' }], {
          paymentMethod: bad,
        }),
      );
      expect(res.status).toBe(400);
    }
    expect(await saleCount()).toBe(0);
    expect(await stockOf(testId('p1'))).toBe(48);
  });

  it('refuses money that does not make sense', async () => {
    const line = { productId: testId('p1'), name: 'Oil Filter', qty: 2, price: '85.00' };
    // A negative discount inflates the total, and pointsGranted is computed from the
    // total that gets stored — points the shop never owed.
    const negativeDiscount = await post(
      bill([line], { subtotal: '170.00', discount: '-50.00', total: '220.00' }),
    );
    expect(negativeDiscount.status).toBe(400);

    const negativeTotal = await post(
      bill([line], { subtotal: '170.00', discount: '200.00', total: '-30.00' }),
    );
    expect(negativeTotal.status).toBe(400);

    // A negative line price is not covered by the three totals above: the two lines
    // cancel to a coherent subtotal/total of 0 while still deducting 2 units of stock
    // and writing a negative `sale_items.price` (only `qty > 0` is CHECKed).
    const negativeLine = await post(
      bill(
        [
          { productId: testId('p1'), name: 'Oil Filter', qty: 1, price: '85.00' },
          { productId: testId('p1'), name: 'Oil Filter', qty: 1, price: '-85.00' },
        ],
        { subtotal: '0.00', total: '0.00' },
      ),
    );
    expect(negativeLine.status).toBe(400);

    // NUMERIC(12,2) would raise 22003 several statements later: a 500 for what is
    // plainly a bad request.
    const absurd = await post(
      bill([{ ...line, qty: 1, price: '20000000000.00' }], {
        subtotal: '20000000000.00',
        total: '20000000000.00',
      }),
    );
    expect(absurd.status).toBe(400);

    expect(await saleCount()).toBe(0);
    expect(await stockOf(testId('p1'))).toBe(48);
  });

  it('keeps the client line numbers, and refuses two lines that share one', async () => {
    const ok = await post({
      id: testId(`s-lineno-${Date.now()}`),
      subtotal: '170.00',
      discount: '0.00',
      total: '170.00',
      paymentMethod: 'เงินสด',
      items: [
        { lineNo: 7, productId: testId('p1'), name: 'Oil Filter', qty: 1, price: '85.00' },
        { lineNo: 3, productId: testId('p8'), name: 'Piston Kit STD', qty: 1, price: '85.00' },
      ],
    });
    expect(ok.status).toBe(201);
    const rows = await admin.query(
      `SELECT line_no, product_id FROM sale_items
        WHERE tenant_id = $1::uuid AND sale_id = $2 ORDER BY line_no`,
      [TENANT, ok.body.data.id],
    );
    // What the receipt in the customer's hand says is what gets stored.
    expect(rows).toEqual([
      { line_no: 3, product_id: testId('p8') },
      { line_no: 7, product_id: testId('p1') },
    ]);

    const clash = await post({
      id: testId(`s-dupline-${Date.now()}`),
      subtotal: '170.00',
      discount: '0.00',
      total: '170.00',
      paymentMethod: 'เงินสด',
      items: [
        { lineNo: 1, productId: testId('p1'), name: 'Oil Filter', qty: 1, price: '85.00' },
        { lineNo: 1, productId: testId('p8'), name: 'Piston Kit STD', qty: 1, price: '85.00' },
      ],
    });
    expect(clash.status).toBe(400);
  });

  it('refuses a bill with no Idempotency-Key, and one with no lines', async () => {
    const keyless = await request(app.getHttpServer())
      .post('/api/v1/sales')
      .set('Authorization', `Bearer ${posToken}`)
      .send(bill([{ productId: testId('p1'), name: 'Oil Filter', qty: 1, price: '85.00' }]));
    expect(keyless.status).toBe(400);
    expect(keyless.body.error.code).toBe('IDEMPOTENCY_KEY_INVALID');

    const empty = await post({ ...bill([]), items: [] });
    expect(empty.status).toBe(400);
    expect(await saleCount()).toBe(0);
  });

  it('accepts a valid client-issued receiptNo and updates doc_counters high-water mark', async () => {
    const res = await post(
      bill([{ productId: testId('p1'), name: 'Oil Filter', qty: 1, price: '85.00' }], {
        receiptNo: 'RC03-2569-10-0042',
      }),
    );
    expect(res.status).toBe(201);
    expect(res.body.data.receiptNo).toBe('RC03-2569-10-0042');

    // First bill of period -> visible via GET /doc-counters
    const counters = await request(app.getHttpServer())
      .get('/api/v1/doc-counters')
      .set('Authorization', `Bearer ${posToken}`);
    expect(counters.status).toBe(200);
    const rcCounter = counters.body.data.counters.find(
      (c: { docType: string; period: string }) => c.docType === 'receipt' && c.period === '2569-10',
    );
    expect(rcCounter).toBeDefined();
    expect(rcCounter.lastNo).toBe(42);
  });

  it('rejects client receiptNo with wrong device_no (400 DOC_NUMBER_INVALID)', async () => {
    const res = await post(
      bill([{ productId: testId('p1'), name: 'Oil Filter', qty: 1, price: '85.00' }], {
        receiptNo: 'RC99-2569-10-0001',
      }),
    );
    expect(res.status).toBe(400);
    expect(res.body.error.code).toBe('DOC_NUMBER_INVALID');
  });

  it('rejects client receiptNo with invalid format or wrong prefix (400 DOC_NUMBER_INVALID)', async () => {
    const malformed = await post(
      bill([{ productId: testId('p1'), name: 'Oil Filter', qty: 1, price: '85.00' }], {
        receiptNo: 'RC12345678ABCD',
      }),
    );
    expect(malformed.status).toBe(400);
    expect(malformed.body.error.code).toBe('DOC_NUMBER_INVALID');

    const wrongPrefix = await post(
      bill([{ productId: testId('p1'), name: 'Oil Filter', qty: 1, price: '85.00' }], {
        receiptNo: 'CN03-2569-10-0001',
      }),
    );
    expect(wrongPrefix.status).toBe(400);
    expect(wrongPrefix.body.error.code).toBe('DOC_NUMBER_INVALID');
  });

  it('returns 409 RECEIPT_NO_CONFLICT when client receiptNo collides with existing bill', async () => {
    const first = await post(
      bill([{ productId: testId('p1'), name: 'Oil Filter', qty: 1, price: '85.00' }], {
        id: testId('s-bill-1'),
        receiptNo: 'RC03-2569-10-0099',
      }),
    );
    expect(first.status).toBe(201);

    const duplicate = await post(
      bill([{ productId: testId('p1'), name: 'Oil Filter', qty: 1, price: '85.00' }], {
        id: testId('s-bill-2'),
        receiptNo: 'RC03-2569-10-0099',
      }),
    );
    expect(duplicate.status).toBe(409);
    expect(duplicate.body.error.code).toBe('RECEIPT_NO_CONFLICT');
  });

  it('rejects missing receiptNo when DOC_NUMBER_FALLBACK=false (400 DOC_NUMBER_REQUIRED)', async () => {
    const prev = process.env.DOC_NUMBER_FALLBACK;
    process.env.DOC_NUMBER_FALLBACK = 'false';
    try {
      const res = await post(
        bill([{ productId: testId('p1'), name: 'Oil Filter', qty: 1, price: '85.00' }]),
      );
      expect(res.status).toBe(400);
      expect(res.body.error.code).toBe('DOC_NUMBER_REQUIRED');
    } finally {
      process.env.DOC_NUMBER_FALLBACK = prev;
    }
  });

  it('stamps the user and the device from the token, never from the body', async () => {
    const res = await post(
      bill([{ productId: testId('p1'), name: 'Oil Filter', qty: 1, price: '85.00' }], {
        deviceId: testId('someone-elses-machine'),
        userId: '00000000-0000-4000-8000-000000000000',
      }),
    );
    const rows = await admin.query(
      `SELECT user_id, device_id FROM sales WHERE tenant_id = $1::uuid AND id = $2`,
      [TENANT, res.body.data.id],
    );
    expect(rows[0].device_id).toBe(fixture.posDeviceId);
    expect(rows[0].user_id).toBe(fixture.userId);
  });
});
