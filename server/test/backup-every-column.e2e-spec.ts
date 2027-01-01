import { afterAll, beforeAll, beforeEach, describe, expect, it } from 'vitest';
import { buildTenantSnapshot } from '../src/backup/tenant-snapshot.js';
import { TenantImportService } from '../src/platform/tenant-import.service.js';
import {
  createTestApp,
  resetTenant,
  TENANT_TABLES_DEPTH_FIRST,
  type TenantFixture,
  type TestApp,
} from './support/fixture.js';
import { testId } from './support/test-ids.js';

/**
 * A backup gives back every column of every table a shop has. One row (or two) per table with
 * every column filled in, export, wipe, import, compare.
 *
 * 🔴 A new table or column makes this red until the export and the import carry it (and it has a
 * value in `ROWS`), or it stands in one of the two lists below with the reason why not.
 */
const NOT_IN_THE_FILE: Record<string, string> = {
  audit_log: 'append-only, an import leaves it as it is',
  devices: 'the tills themselves: an import into the same shop keeps them',
  users: 'the login: an import keeps it, and a file must not carry a password hash',
  refresh_families: 'login sessions, not shop data',
  idempotency_keys: 'answers of the last 24 hours',
  import_jobs: 'the record of the import itself',
  doc_counters: 'raised to the highest number in the file (owner-import.e2e-spec)',
  sale_photos: 'kept by an import, bills find theirs by id; the files are in backup-db.sh',
  owner_review_items: 'the to-do list for the owner: a restore starts without one',
  tenant_meta: 'stores of a newer app version; no code of this server writes one',
};
const NOT_BACK: Record<string, string> = {
  'products.image_key': 'only together with its image in the ZIP (product-images.e2e-spec)',
  'products.updated_at': 'stamped by the import, so that every device pulls the row',
  'customers.updated_at': 'the same',
  'mechanics.updated_at': 'the same',
  'payment_accounts.updated_at': 'the same',
  'settings.updated_at': 'nothing reads it',
  'shifts.is_active': 'an open drawer comes back archived: no till could close it (owner-import.e2e-spec)',
  'parked_sales.device_id': 'nothing reads it, every till sees every parked bill',
};

type Row = Record<string, unknown>;
const SHOP = testId('backup-every-column-shop');
const OTHER_SHOP = testId('backup-every-column-other');
const id = (name: string) => testId(`backup-every-column-${name}`);
const at = (day: number) => new Date(Date.UTC(2026, 10, day, 3, 4, 5, 678));
const PNG = Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 1, 2, 3, 4, 5]);

/** Parents before children. Over the rows of a table, every column has a value that is not its default. */
const ROWS = (f: TenantFixture): [table: string, rows: Row[]][] => [
  ['settings', [{ shop_name: 'ร้าน', shop_name_en: 'Shop', tax_rate: 3, quote_valid_days: 9, address: 'a', phone: 'p', cashier_name: 'c', tax_id: 't', branch_no: 'b' }]],
  ['categories', [{ name: 'หนึ่ง', position: 0 }, { name: 'สอง', position: 1 }]],
  ['products', [
    { id: id('p1'), part_no: 'P-1', name: 'n', name_th: 'nt', category: 'สอง', brand: 'b', price: 9.5, cost: 3.25, stock: 7, min_stock: 2, compat: 'c', image_key: 'a'.repeat(32) },
    // Deleted, and its part number entered again (p1).
    { id: id('p2'), part_no: 'p-1', name: 'n2', name_th: 'nt2', category: 'หนึ่ง', brand: 'b', price: 1, cost: 1, stock: 1, min_stock: 1, deleted_at: at(2) },
  ]],
  ['suppliers', [{ id: id('sup'), product_id: id('p1'), name: 's', unit_cost: 2.5, freight: 1.5 }]],
  ['customers', [{ id: id('c'), code: 'CUS001', name: 'n', name_th: 'nt', phone: 'p', address: 'a', points: 4, total_spend: 44.5, created_at: at(1), deleted_at: at(3) }]],
  ['mechanics', [{ id: id('m'), code: 'M001', name: 'n', name_th: 'nt', nickname: 'nn', shop_name: 's', phone: 'p', note: 'o', credit_limit: 500, credit_balance: 20, total_sales: 30, total_credit: 1, total_discount: 2, total_markup: 3, created_at: at(1), deleted_at: at(4) }]],
  ['payment_accounts', [
    { id: id('pa1'), nickname: 'a', bank_code: 'KTB', kind: 'promptpay', promptpay_id: '0812345678', is_default: true, sort_order: 1, created_at: at(1) },
    { id: id('pa2'), nickname: 'b', bank_code: 'SCB', kind: 'image', image: PNG, image_mime: 'image/png', sort_order: 2, created_at: at(1), deleted_at: at(2) },
  ]],
  ['shifts', [{ id: id('sh'), date_str: '2026-11-05', starting_cash: 100, opened_at: at(5), closed_at: at(6), physical_cash: 90, is_active: false, auto_archived: true, archived_at: at(7), opened_by: f.userId, device_id: f.posDeviceId }]],
  ['drawer_entries', [{ id: id('de'), shift_id: id('sh'), type: 'out', amount: 5, note: 'n', created_at: at(5), created_by: f.userId }]],
  ['sales', [
    { id: id('s1'), receipt_no: 'RC01-2569-11-0001', subtotal: 100, discount: 10, total: 90, payment_method: 'เครดิตช่าง', customer_id: id('c'), customer_name: 'cn', mechanic_id: id('m'), mechanic_name: 'mn', mechanic_delta: -1.5, points_granted: 9, date: at(5), voided: true, voided_at: at(6), shift_id: id('sh'), user_id: f.userId, device_id: f.posDeviceId, sold_offline: true, void_reason: 'r' },
    { id: id('s2'), receipt_no: 'RC01-2569-11-0002', subtotal: 50, discount: 0, total: 50, payment_method: 'โอน/QR', date: at(5), payment_account_id: id('pa1') },
    // Releases before #906 took a credit bill without a mechanic, and its backup must still go in.
    { id: id('s3'), receipt_no: 'RC01-2569-11-0003', subtotal: 50, discount: 0, total: 50, payment_method: 'เครดิตช่าง', date: at(5), device_id: f.posDeviceId },
  ]],
  ['sale_items', [{ sale_id: id('s1'), line_no: 1, product_id: id('p1'), part_no: 'P-1', name: 'n', name_th: 'nt', qty: 2, price: 50, cost_at_sale: 3.25 }]],
  ['returns', [{ id: id('r'), cn_no: 'CN01-2569-11-0001', sale_id: id('s1'), receipt_no: 'RC01-2569-11-0001', refund_subtotal: 50, refund_discount: 5, refund_total: 45, refund_method: 'เงินสด', reason: 'r', customer_id: id('c'), mechanic_id: id('m'), mechanic_name: 'mn', date: at(5), shift_id: id('sh') }]],
  ['return_items', [{ return_id: id('r'), line_no: 1, product_id: id('p1'), name: 'n', qty: 1, price: 50, original_qty: 2, cost_at_sale: 3.25 }]],
  ['credit_payments', [{ id: id('cp'), receipt_no: 'CP01-2569-11-0001', mechanic_id: id('m'), amount: 15, note: 'n', date: at(5), payment_method: 'เงินสด', shift_id: id('sh') }]],
  ['purchase_orders', [
    { id: id('po1'), po_no: 'PO01-2569-11-0001', supplier: 's', status: 'received', created_at: at(1), received_at: at(2) },
    { id: id('po2'), po_no: 'PO01-2569-11-0002', supplier: 's', status: 'cancelled', created_at: at(1), cancelled_at: at(2) },
  ]],
  ['po_items', [{ po_id: id('po1'), line_no: 1, part_no: 'P-1', name: 'n', qty: 3, cost: 4.5 }]],
  ['quotes', [{ id: id('q'), quote_no: 'QT01-2569-11-0001', status: 'converted', date: at(1), valid_until: at(9), converted_at: at(5), converted_sale_id: id('s1'), subtotal: 100, discount: 10, total: 90, customer_name: 'cn', customer_phone: 'cp', notes: 'n', valid_days: 8 }]],
  ['quote_items', [{ quote_id: id('q'), line_no: 1, product_id: id('p1'), name: 'n', qty: 2, price: 50 }]],
  ['movements', [{ id: id('mv'), product_id: id('p1'), part_no: 'P-1', name: 'n', delta: -2, type: 'sale', note: 'n', stock_after: 7, ref_id: id('s1'), date: at(5) }]],
  // As the server stores one: no id inside the payload.
  ['parked_sales', [{ id: id('pk'), parked_at: at(8), device_id: f.posDeviceId, payload: { cart: [1] } }]],
];

describe('a backup gives back every column (e2e)', () => {
  let fixture: TestApp;
  let shop: TenantFixture;

  const put = async (table: string, row: Row) => {
    const cols = Object.keys(row);
    await fixture.admin.query(
      `INSERT INTO ${table} (tenant_id, ${cols.join(', ')}) VALUES ($1::uuid, ${cols.map((_, i) => `$${i + 2}`).join(', ')})`,
      [SHOP, ...cols.map((c) => (c === 'payload' ? JSON.stringify(row[c]) : row[c]))],
    );
  };
  /** Every row of a table, comparable: `Date` and `Buffer` as text, in one fixed order. */
  const read = async (table: string, tenantId = SHOP): Promise<Row[]> => {
    const rows = (await fixture.admin.query(`SELECT to_jsonb(t) - 'tenant_id' AS r FROM ${table} t WHERE tenant_id = $1::uuid`, [tenantId])) as { r: Row }[];
    return rows.map(({ r }) => r).sort((a, b) => JSON.stringify(a).localeCompare(JSON.stringify(b)));
  };
  const readAll = async (tenantId = SHOP) =>
    Object.fromEntries(await Promise.all(ROWS(shop).map(async ([t]) => [t, await read(t, tenantId)] as const)));
  const without = (all: Record<string, Row[]>, dropped: string[]) =>
    Object.fromEntries(
      Object.entries(all).map(([t, rows]) => [
        t,
        rows.map((r) => Object.fromEntries(Object.entries(r).filter(([c]) => !dropped.includes(`${t}.${c}`)))),
      ]),
    );
  const exported = async (): Promise<Record<string, any>> =>
    JSON.parse(JSON.stringify((await buildTenantSnapshot(fixture.admin.manager, SHOP)).snapshot));
  const importInto = async (tenantId: string, file: Record<string, any>) => {
    const adminId = id('admin');
    await fixture.admin.query(
      `INSERT INTO platform_admins (id, username, password_hash, display_name) VALUES ($1::uuid, $1::text, 'x', 'x') ON CONFLICT DO NOTHING`,
      [adminId],
    );
    await fixture.app.get(TenantImportService).importSnapshot(tenantId, file, adminId);
  };

  beforeAll(async () => {
    fixture = await createTestApp();
  });
  afterAll(async () => {
    for (const tenant of [SHOP, OTHER_SHOP]) {
      for (const table of TENANT_TABLES_DEPTH_FIRST) {
        await fixture.admin.query(`DELETE FROM ${table} WHERE tenant_id = $1::uuid`, [tenant]);
      }
      await fixture.admin.query(`DELETE FROM tenants WHERE id = $1::uuid`, [tenant]);
    }
    await fixture.admin.query(`DELETE FROM platform_admins WHERE id = $1`, [id('admin')]);
    await fixture.app.close();
  });
  beforeEach(async () => {
    shop = await resetTenant(fixture.admin, SHOP, { cache: fixture.cache });
    await resetTenant(fixture.admin, OTHER_SHOP, { cache: fixture.cache });
    for (const [table, rows] of ROWS(shop)) for (const row of rows) await put(table, row);
  });

  it('every table and every column is either filled in here or on a list with its reason', async () => {
    const cols = (await fixture.admin.query(
      `SELECT c.table_name AS t, c.column_name AS c, c.column_default AS d
         FROM information_schema.columns c JOIN information_schema.tables x USING (table_schema, table_name)
        WHERE table_schema = 'public' AND x.table_type = 'BASE TABLE' AND c.column_name <> 'tenant_id'
          AND EXISTS (SELECT 1 FROM information_schema.columns k
                       WHERE k.table_schema = 'public' AND k.table_name = c.table_name AND k.column_name = 'tenant_id')`,
    )) as { t: string; c: string; d: string | null }[];
    const all = await readAll();

    const missing: string[] = [];
    for (const { t, c, d } of cols) {
      if (t in NOT_IN_THE_FILE || `${t}.${c}` in NOT_BACK) continue;
      const literal = d === null ? null : ((await fixture.admin.query(`SELECT to_jsonb(${d}) AS v`))[0].v as unknown);
      if (!(all[t] ?? []).some((r) => r[c] !== null && r[c] !== literal)) missing.push(`${t}.${c}`);
    }
    expect(missing, 'no value for these in ROWS').toEqual([]);
  });

  it('export, wipe, import: everything is as it was', async () => {
    const before = await readAll();
    const file = await exported();
    const users = await fixture.admin.query(`SELECT * FROM users WHERE tenant_id = $1::uuid`, [SHOP]);
    const devices = await fixture.admin.query(`SELECT * FROM devices WHERE tenant_id = $1::uuid`, [SHOP]);
    for (const [table] of ROWS(shop).reverse()) {
      await fixture.admin.query(`DELETE FROM ${table} WHERE tenant_id = $1::uuid`, [SHOP]);
    }
    expect([users.length, devices.length]).toEqual([1, 2]);

    await importInto(SHOP, file);

    const parked = before.parked_sales[0];
    // The file keeps the bill's id and time inside the cart, as the app's own backup does.
    parked.payload = { ...(parked.payload as Row), id: parked.id, parkedAt: at(8).toISOString() };
    const dropped = Object.keys(NOT_BACK);
    expect(without(await readAll(), dropped)).toEqual(without(before, dropped));
  });

  it('into another shop: the history comes along, the tills and the login of the old one do not', async () => {
    await importInto(OTHER_SHOP, await exported());
    expect((await read('sales', OTHER_SHOP)).map((r) => [r.shift_id, r.sold_offline, r.user_id, r.device_id])).toEqual(
      (await read('sales')).map((r) => [r.shift_id, r.sold_offline, null, null]),
    );
    expect(await read('shifts', OTHER_SHOP)).toMatchObject([{ opened_by: null, device_id: null }]);
    expect(await read('drawer_entries', OTHER_SHOP)).toMatchObject([{ created_by: null }]);
  });

  it('a backup from before these columns were in the file still goes in', async () => {
    const file = await exported();
    const NEW_KEYS = ['deletedAt', 'shiftId', 'userId', 'deviceId', 'soldOffline', 'voidReason', 'cost', 'method', 'refId', 'convertedSaleId', 'openedBy', 'createdBy'];
    // Such a file never had two parts with one number: it was refused.
    file.sa_products = file.sa_products.filter((p: Row) => p.id === id('p1'));
    const strip = (rows: Row[]) => {
      for (const r of rows) for (const k of NEW_KEYS) delete r[k];
    };
    for (const store of ['sa_products', 'sa_sales', 'sa_returns', 'sa_credit_payments', 'sa_movements', 'sa_quotes', 'sa_shift_history']) {
      strip(file[store]);
      for (const r of file[store]) strip([...(r.entries ?? []), ...(store === 'sa_returns' ? r.items : [])]);
    }
    await importInto(OTHER_SHOP, file);
    expect(await read('sales', OTHER_SHOP)).toHaveLength(3);
    expect(await read('returns', OTHER_SHOP)).toMatchObject([{ shift_id: null }]);
  });
});
