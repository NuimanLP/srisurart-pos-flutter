import { randomUUID } from 'node:crypto';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { RequestMethod, type INestApplication } from '@nestjs/common';
import { ModulesContainer } from '@nestjs/core';
import type { Redis } from 'ioredis';
import sharp from 'sharp';
import request from 'supertest';
import { DataSource } from 'typeorm';
import {
  accessToken,
  createTestApp,
  resetTenant,
  seedCustomer,
  seedMechanic,
  seedOpenShift,
  seedProduct,
  seedSettings,
  type TenantFixture,
} from './support/fixture.js';

// DoD line 2 (03_ARCHITECTURE.md §8): no shop reads or changes another shop's rows.
//
// The routes come from the running app, so a new one is tested, or fails here until it is
// classified in one of the tables below. The database side, table by table, is in
// `schema.e2e-spec.ts` (policies) and `tenant-isolation-sweep.e2e-spec.ts` (rows).

const A = '11111111-aaaa-4aaa-8aaa-111111111111';
const B = '22222222-bbbb-4bbb-8bbb-222222222222';
/** In every name and note of shop B, so that shop A seeing any of them is a leak. */
const MARK = 'ZZBMARK';
/** Shop B's one price, and the value of its stock at cost (9 left at 71.30): the reports. */
const PRICE = '1234.50';
const STOCK_VALUE = '641.70';

type Method = 'get' | 'post' | 'put' | 'patch' | 'delete';
type Ids = Record<string, string>;
interface Request {
  /** `method /path/:param`, exactly as the app declares it. */
  route: string;
  /** The parameters, by name, as keys of `ids`; `id` is the default for `:id`. */
  params?: Ids;
  query?: string;
  body?: (ids: Ids) => object;
}

/** Open to a caller with no token, on purpose. */
const PUBLIC = [
  'get /health/live',
  'get /health/ready',
  'get /metrics',
  'post /auth/token',
  'post /auth/refresh',
  'post /auth/change-password',
  'post /auth/device',
  'post /platform/auth/token',
];

/** Answers the same to every shop. */
const NOTHING_OF_A_SHOP = ['get /ai/status'];
/** What a list cannot answer without; both name a row of shop B. */
const LIST_QUERY: Record<string, (ids: Ids) => string> = {
  'get /reports/closing': (ids) => `&shiftId=${ids.shift}`,
  'get /reports/product-sales': (ids) => `&productId=${ids.product}`,
};

/** Another shop's job is a 404 there too: a job needs the worker, which this file does not run. */
const TESTED_ELSEWHERE: Record<string, string> = {
  'get /backup/jobs/:id': 'backup.e2e-spec.ts, AC5',
  'get /backup/jobs/:id/download': "backup.spec.ts, 404s another tenant's job",
  'get /backup/import/:jobId': "owner-import.e2e-spec.ts, never shows another shop's job",
};

const PNG = await sharp({ create: { width: 40, height: 30, channels: 3, background: '#c33' } })
  .png()
  .toBuffer();

const line = (ids: Ids) => ({
  lineNo: 1,
  productId: ids.product,
  partNo: `${MARK}-P`,
  name: 'part',
  qty: 1,
  price: PRICE,
});
const bill = (extra: object) => ({
  id: randomUUID(),
  subtotal: PRICE,
  discount: '0.00',
  total: PRICE,
  paymentMethod: 'เงินสด',
  ...extra,
});

/** One request per route that names a row. Shop B may make it; shop A, with B's ids, may not. */
const BY_ID: Request[] = [
  { route: 'get /customers/:id', params: { id: 'customer' } },
  { route: 'get /customers/:id/sales', params: { id: 'customer' } },
  { route: 'patch /customers/:id', params: { id: 'customer' }, body: () => ({ name: 'taken' }) },
  { route: 'delete /customers/:id', params: { id: 'customer' } },
  { route: 'get /mechanics/:id', params: { id: 'mechanic' } },
  { route: 'get /mechanics/:id/sales', params: { id: 'mechanic' } },
  { route: 'patch /mechanics/:id', params: { id: 'mechanic' }, body: () => ({ name: 'taken' }) },
  { route: 'delete /mechanics/:id', params: { id: 'mechanicWithoutTab' } },
  {
    route: 'post /mechanics/:id/credit-payments',
    params: { id: 'mechanic' },
    body: () => ({ amount: '1.00', paymentMethod: 'เงินสด' }),
  },
  { route: 'get /products/:id', params: { id: 'product' } },
  { route: 'get /products/:id/suppliers', params: { id: 'product' } },
  { route: 'patch /products/:id', params: { id: 'product' }, body: () => ({ name: 'taken' }) },
  { route: 'delete /products/:id', params: { id: 'product' } },
  {
    route: 'post /products/:id/adjust-stock',
    params: { id: 'product' },
    body: () => ({ delta: -1, type: 'adjustment-out' }),
  },
  { route: 'put /products/:id/image', params: { id: 'product' }, body: () => PNG },
  { route: 'delete /products/:id/image', params: { id: 'product' } },
  { route: 'patch /suppliers/:id', params: { id: 'supplier' }, body: () => ({ name: 'taken' }) },
  { route: 'delete /suppliers/:id', params: { id: 'supplier' } },
  { route: 'delete /categories/:name', params: { name: 'category' } },
  { route: 'get /purchase-orders/:id', params: { id: 'po' } },
  { route: 'post /purchase-orders/:id/receive', params: { id: 'po' } },
  { route: 'post /purchase-orders/:id/cancel', params: { id: 'po' } },
  { route: 'delete /purchase-orders/:id', params: { id: 'po' } },
  { route: 'get /quotes/:id', params: { id: 'quote' } },
  { route: 'patch /quotes/:id', params: { id: 'quote' }, body: () => ({ notes: 'taken' }) },
  { route: 'delete /quotes/:id', params: { id: 'quote' } },
  { route: 'post /quotes/:id/duplicate', params: { id: 'quote' } },
  {
    route: 'post /quotes/:id/convert',
    params: { id: 'quote' },
    body: () => ({ id: randomUUID(), paymentMethod: 'เงินสด' }),
  },
  { route: 'get /sales/:id', params: { id: 'sale' } },
  { route: 'get /sales/:id/refunded-qty', params: { id: 'sale' } },
  { route: 'post /sales/:id/void', params: { id: 'sale' }, body: () => ({ reason: 'taken' }) },
  { route: 'post /sales/:id/settle', params: { id: 'sale' } },
  { route: 'get /sales/:saleId/photos', params: { saleId: 'sale' } },
  {
    route: 'put /sales/:saleId/photos/:photoId',
    params: { saleId: 'sale', photoId: 'newPhoto' },
    query: '?takenAt=2026-10-12T07:05:11.000Z&sortOrder=1',
    body: () => PNG,
  },
  {
    route: 'get /sales/:saleId/photos/:photoId/:variant',
    params: { saleId: 'sale', photoId: 'photo', variant: 'thumbnail' },
  },
  { route: 'delete /parked-sales/:id', params: { id: 'parked' } },
  {
    route: 'patch /payment-accounts/:id',
    params: { id: 'account' },
    body: () => ({ nickname: 'taken' }),
  },
  { route: 'delete /payment-accounts/:id', params: { id: 'account' } },
  { route: 'post /review-items/:id/reviewed', params: { id: 'review' } },
  { route: 'post /devices/:id/retire', params: { id: 'spareDevice' } },
  // Named in the body, not in the path.
  { route: 'post /sales', body: (ids) => bill({ items: [line(ids)] }) },
  {
    route: 'post /returns',
    body: (ids) => ({ saleId: ids.sale, refundMethod: 'เงินสด', items: [line(ids)] }),
  },
];

const storage = mkdtempSync(join(tmpdir(), 'cross-tenant-'));
const envBefore = {
  SALE_PHOTOS_DIR: process.env.SALE_PHOTOS_DIR,
  PRODUCT_IMAGES_DIR: process.env.PRODUCT_IMAGES_DIR,
};
process.env.SALE_PHOTOS_DIR = join(storage, 'sale-photos');
process.env.PRODUCT_IMAGES_DIR = join(storage, 'products');

/** Every `method /path` the app serves. */
function routesOf(app: INestApplication): string[] {
  const list = (value: string | string[]) => (Array.isArray(value) ? value : [value]);
  const routes = new Set<string>();
  for (const module of app.get(ModulesContainer).values()) {
    for (const { metatype } of module.controllers.values()) {
      const controller = metatype as { prototype: Record<string, object> };
      for (const base of list(Reflect.getMetadata('path', controller) ?? '')) {
        for (const name of Object.getOwnPropertyNames(controller.prototype)) {
          const handler = controller.prototype[name]!;
          if (name === 'constructor' || !Reflect.hasMetadata('path', handler)) continue;
          const method = RequestMethod[Reflect.getMetadata('method', handler)]!.toLowerCase();
          for (const sub of list(Reflect.getMetadata('path', handler))) {
            routes.add(`${method} ${`/${base}/${sub}`.replace(/\/+/g, '/').replace(/(.)\/$/, '$1')}`);
          }
        }
      }
    }
  }
  return [...routes].sort();
}

describe('Cross-tenant isolation over every route (DoD line 2, 03_ARCHITECTURE.md §8)', () => {
  let app: INestApplication;
  let admin: DataSource;
  let cache: Redis;
  let routes: string[];
  let tokenA: string;
  let tokenB: string;
  let ids: Ids;

  const send = (route: string, url: string, token: string | null, body?: object) => {
    const method = route.split(' ')[0] as Method;
    let req = request(app.getHttpServer())[method](`/api/v1${url}`).set('Idempotency-Key', randomUUID());
    if (token) req = req.set('Authorization', `Bearer ${token}`);
    if (Buffer.isBuffer(body)) req = req.set('Content-Type', 'image/png');
    return req.send(body);
  };
  const urlOf = (r: Request) =>
    r.route
      .split(' ')[1]!
      .replace(/:(\w+)/g, (_, name: string) => encodeURIComponent(ids[r.params![name]!]!)) +
    (r.query ?? '');

  const posToken = (tenantId: string, f: TenantFixture) =>
    accessToken({
      tenantId,
      userId: f.userId,
      role: 'owner',
      deviceId: f.posDeviceId,
      deviceRole: 'pos',
    });

  /** Two shops: A with an open drawer and nothing else, B with one row of everything. */
  async function seed(): Promise<void> {
    const a = await resetTenant(admin, A, { cache });
    const b = await resetTenant(admin, B, { cache, posDeviceNo: 2 });
    tokenA = posToken(A, a);
    tokenB = posToken(B, b);
    await seedOpenShift(admin, A, a.posDeviceId);
    ids = {
      category: `${MARK}-category`,
      thumbnail: 't',
      spareDevice: b.backofficeDeviceId,
      shift: await seedOpenShift(admin, B, b.posDeviceId),
      user: b.userId,
    };
    for (const kind of [
      'product', 'customer', 'mechanic', 'mechanicWithoutTab', 'supplier', 'sale', 'quote',
      'parked', 'account', 'review', 'photo', 'newPhoto', 'oldShift', 'returnedSale',
    ]) ids[kind] = randomUUID();
    await seedSettings(admin, B, { shopName: MARK });
    await seedProduct(admin, B, {
      id: ids.product!, partNo: `${MARK}-P`, name: MARK, price: Number(PRICE), cost: 71.3, stock: 10,
    });
    await seedProduct(admin, B, {
      id: randomUUID(), partNo: `${MARK}-LOW`, name: MARK, price: 1, cost: 1, stock: 0,
    });
    await seedCustomer(admin, B, { id: ids.customer!, code: `${MARK}-C`, name: MARK });
    await seedMechanic(admin, B, {
      id: ids.mechanic!, code: `${MARK}-M`, name: MARK, creditBalance: 500, creditLimit: 9999,
    });
    await seedMechanic(admin, B, { id: ids.mechanicWithoutTab!, code: `${MARK}-N`, name: MARK });
    const insert = (sql: string, ...values: unknown[]) => admin.query(sql, [B, ...values]);
    await insert(`UPDATE devices SET label = $2 WHERE tenant_id = $1::uuid`, MARK);
    await insert(`INSERT INTO categories (tenant_id, name, position) VALUES ($1::uuid, $2, 1)`, ids.category);
    await insert(
      `INSERT INTO suppliers (tenant_id, id, product_id, name, unit_cost) VALUES ($1::uuid, $2, $3, $4, 50)`,
      ids.supplier, ids.product, MARK,
    );
    await insert(
      `INSERT INTO quotes (tenant_id, id, quote_no, status, valid_until, subtotal, total)
       VALUES ($1::uuid, $2, $3, 'open', now() + interval '30 days', 100, 100)`,
      ids.quote, `${MARK}-QT`,
    );
    await insert(
      `INSERT INTO quote_items (tenant_id, quote_id, line_no, product_id, name, qty, price)
       VALUES ($1::uuid, $2, 1, $3, $4, 1, 100)`,
      ids.quote, ids.product, MARK,
    );
    await insert(
      `INSERT INTO parked_sales (tenant_id, id, payload) VALUES ($1::uuid, $2, $3::jsonb)`,
      ids.parked, JSON.stringify({ note: MARK }),
    );
    await insert(
      `INSERT INTO payment_accounts (tenant_id, id, nickname, bank_code, kind, promptpay_id, is_default)
       VALUES ($1::uuid, $2, $3, 'KBANK', 'promptpay', '0812345678', true)`,
      ids.account, MARK,
    );
    await insert(
      `INSERT INTO owner_review_items (tenant_id, id, kind, ref_id, details)
       VALUES ($1::uuid, $2, 'shift_uncounted', $3, $4::jsonb)`,
      ids.review, ids.shift, JSON.stringify({ note: MARK }),
    );
    await insert(
      `INSERT INTO shifts (tenant_id, id, date_str, starting_cash, opened_at, is_active, device_id)
       VALUES ($1::uuid, $2, '2026-01-02', 0, '2026-01-02', FALSE, $3)`,
      ids.oldShift, b.posDeviceId,
    );
    // The rest through the API, as the shop itself would.
    const made = async (route: string, body: object, url = route.split(' ')[1]!) => {
      const res = await send(route, url, tokenB, body);
      if (res.status >= 300) throw new Error(`seed ${route}: ${res.status} ${res.text}`);
      return res.body.data as { id: string };
    };
    await made('post /sales', bill({ id: ids.sale, items: [line(ids)] }));
    await made('post /sales', bill({ id: ids.returnedSale, items: [line(ids)] }));
    await made('post /returns', {
      saleId: ids.returnedSale, refundMethod: 'เงินสด', reason: MARK, items: [line(ids)],
    });
    ids.po = (
      await made('post /purchase-orders', {
        supplier: MARK,
        items: [{ partNo: `${MARK}-P`, name: MARK, qty: 1, cost: '50.00' }],
      })
    ).id;
    await made(
      'put /photo', PNG, `/sales/${ids.sale}/photos/${ids.photo}?takenAt=2026-10-12T07:05:11.000Z&sortOrder=0`,
    );
  }

  /** All rows of shop B, one digest per table; the tables come from the catalogue. */
  async function rowsOfB(): Promise<Record<string, string>> {
    const tables = (await admin.query(
      `SELECT c.relname AS name FROM pg_class c
         JOIN pg_attribute a ON a.attrelid = c.oid AND a.attname = 'tenant_id'
        WHERE c.relnamespace = 'public'::regnamespace AND c.relkind = 'r' ORDER BY 1`,
    )) as { name: string }[];
    const digests: Record<string, string> = {};
    for (const { name } of tables) {
      const [row] = await admin.query(
        `SELECT md5(coalesce(string_agg(x::text, ',' ORDER BY x::text), '')) AS h
           FROM ${name} x WHERE x.tenant_id = $1::uuid`,
        [B],
      );
      digests[name] = row.h;
    }
    return digests;
  }

  beforeAll(async () => {
    ({ app, admin, cache } = await createTestApp());
    routes = routesOf(app);
  });
  beforeEach(seed);

  afterAll(async () => {
    for (const tenant of [A, B]) {
      await resetTenant(admin, tenant, { cache });
      await admin.query(`DELETE FROM tenants WHERE id = $1::uuid`, [tenant]);
    }
    await app?.close();
    rmSync(storage, { recursive: true, force: true });
    for (const [name, value] of Object.entries(envBefore)) {
      if (value === undefined) delete process.env[name];
      else process.env[name] = value;
    }
  });

  it('every route with a parameter is classified, and the tables name no route that is gone', () => {
    const known = [...BY_ID.map((r) => r.route), ...Object.keys(TESTED_ELSEWHERE)];
    const byId = routes.filter((r) => r.includes(':') && !r.includes(' /platform'));
    expect(byId.filter((r) => !known.includes(r))).toEqual([]);
    expect([...known, ...PUBLIC, ...NOTHING_OF_A_SHOP].filter((r) => !routes.includes(r))).toEqual([]);
  });

  it("refuses every route that is not public without a token, and /platform with a shop's token", async () => {
    const answered: string[] = [];
    for (const route of routes) {
      if (PUBLIC.includes(route)) continue;
      const url = route.split(' ')[1]!.replace(/:\w+/g, randomUUID());
      const callers = [null, ...(url.startsWith('/platform') ? [tokenB] : [])];
      for (const token of callers) {
        const { status } = await send(route, url, token);
        if (![401, 403].includes(status)) answered.push(`${route} -> ${status}`);
      }
    }
    expect(answered).toEqual([]);
  });

  it("no list shows another shop's rows, and each does show the shop its own", async () => {
    const lists = routes.filter(
      (r) => r.startsWith('get ') && !r.includes(':') && !r.includes(' /platform') && !PUBLIC.includes(r),
    );
    const signs = [MARK, PRICE, STOCK_VALUE, ids.shift!, ids.oldShift!, ids.user!, '"docType":"receipt"'];
    const leaks: string[] = [];
    const empty: string[] = [];
    for (const route of lists) {
      const url = `${route.split(' ')[1]}?from=2000-01-01&to=2100-01-01${LIST_QUERY[route]?.(ids) ?? ''}`;
      const seen = async (token: string) => {
        const { text } = await send(route, url, token);
        return signs.some((sign) => text.includes(sign));
      };
      if (await seen(tokenA)) leaks.push(route);
      if (!(await seen(tokenB))) empty.push(route);
    }
    expect(leaks).toEqual([]);
    // Not here: either seed a row of shop B for it, or say above that it holds none.
    expect(empty).toEqual(NOTHING_OF_A_SHOP);
  });

  it('no pooled connection keeps a shop after its request', async () => {
    const ds = app.get(DataSource);
    const seen = await Promise.all(
      // As many at once as the pool holds, so every connection answers.
      Array.from({ length: 8 }, () => ds.query(`SELECT count(*)::int AS n FROM products`)),
    );
    expect(seen.map((rows) => rows[0].n)).toEqual(Array(8).fill(0));
  });

  it.each(BY_ID)("$route: another shop's id shows nothing and changes nothing", async (r) => {
    const url = urlOf(r);
    const before = await rowsOfB();
    const theirs = await send(r.route, url, tokenA, r.body?.(ids));
    // A refusal or an empty answer. The id itself may come back: shop A sent it.
    expect(theirs.status).toBeLessThan(500);
    expect((theirs.text ?? '').replaceAll(ids.category!, '')).not.toContain(MARK);
    expect(await rowsOfB()).toEqual(before);
    // The same request is a good one when the shop makes it itself.
    const own = await send(r.route, url, tokenB, r.body?.(ids));
    expect([own.status, own.body?.error]).toEqual([expect.toBeOneOf([200, 201]), undefined]);
  });
});
