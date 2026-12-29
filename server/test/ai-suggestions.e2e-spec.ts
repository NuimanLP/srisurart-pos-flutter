import { createServer, request as httpRequest, type Server } from 'node:http';
import type { AddressInfo } from 'node:net';
import type { INestApplication } from '@nestjs/common';
import request from 'supertest';
import sharp from 'sharp';
import type { DataSource } from 'typeorm';
import { vi } from 'vitest';
import { accessToken, createTestApp, resetTenant, type TenantFixture } from './support/fixture.js';

const TENANT = 'a1f11000-1111-4111-8111-a1f110000001';
const OTHER = 'a1f11000-2222-4222-8222-a1f110000002';
const PATH = '/api/v1/ai/product-suggestions';

describe('AI product suggestions (e2e)', () => {
  let app: INestApplication;
  let off: INestApplication;
  let admin: DataSource;
  let fixture: TenantFixture;
  let ollama: Server;
  let lastRequest: {
    format: { properties: { category: { enum: string[] } } };
    messages: { images?: string[] }[];
  } | null = null;
  let photo: Buffer;
  let hold = false;
  let held = 0;
  let hungUp = 0;
  const saved = {
    key: process.env.AI_GEMINI_API_KEY,
    url: process.env.AI_OLLAMA_URL,
    model: process.env.AI_OLLAMA_MODEL,
  };
  const restore = (name: string, value: string | undefined) => {
    if (value === undefined) delete process.env[name];
    else process.env[name] = value;
  };

  const token = (role = 'owner', device = true) =>
    accessToken({
      tenantId: TENANT,
      userId: fixture.userId,
      role,
      ...(device ? { deviceId: fixture.backofficeDeviceId, deviceRole: 'backoffice' as const } : {}),
    });
  const send = (body: Buffer, t = token(), type = 'image/jpeg', target = app) =>
    request(target.getHttpServer()).post(PATH).set('Authorization', `Bearer ${t}`).set('Content-Type', type).send(body);

  beforeAll(async () => {
    photo = await sharp({ create: { width: 300, height: 200, channels: 3, background: '#357' } }).jpeg().toBuffer();
    ollama = createServer((req, res) => {
      if (hold) {
        held++;
        res.on('close', () => hungUp++);
        return;
      }
      let body = '';
      req.on('data', (c) => (body += c));
      req.on('end', () => {
        lastRequest = JSON.parse(body);
        res.end(JSON.stringify({ message: { content: JSON.stringify({
          name_en: 'Brake Fluid 00279-00074', name_th: 'น้ำมันเบรก', name_th_printed: false,
          brand: 'Bardahl', category: 'หมวดร้านอื่น', part_no: '00279-00074', barcode: null, unsure: [],
        }) } }));
      });
    });
    await new Promise<void>((r) => ollama.listen(0, '127.0.0.1', r));
    // With a key set, these tests would send their photos to Google.
    delete process.env.AI_GEMINI_API_KEY;
    delete process.env.AI_OLLAMA_URL;
    off = (await createTestApp()).app;
    process.env.AI_OLLAMA_URL = `http://127.0.0.1:${(ollama.address() as AddressInfo).port}/`;
    process.env.AI_OLLAMA_MODEL = 'fake';
    const t = await createTestApp();
    ({ app, admin } = t);
    fixture = await resetTenant(admin, TENANT, { cache: t.cache });
    await resetTenant(admin, OTHER, { cache: t.cache });
    await admin.query(
      `INSERT INTO categories (tenant_id, name, position) VALUES ($1, 'หมวดร้านนี้', 0), ($2, 'หมวดร้านอื่น', 0)`,
      [TENANT, OTHER],
    );
  });

  afterAll(async () => {
    restore('AI_GEMINI_API_KEY', saved.key);
    restore('AI_OLLAMA_URL', saved.url);
    restore('AI_OLLAMA_MODEL', saved.model);
    await resetTenant(admin, TENANT);
    await resetTenant(admin, OTHER);
    await admin.query(`DELETE FROM tenants WHERE id = ANY($1::uuid[])`, [[TENANT, OTHER]]);
    await app.close();
    await off.close();
    ollama.closeAllConnections();
    ollama.close();
  });

  it('GET /ai/status says whether the feature is on', async () => {
    const status = (a: INestApplication) =>
      request(a.getHttpServer()).get('/api/v1/ai/status').set('Authorization', `Bearer ${token()}`);
    expect((await status(app)).body.data).toEqual({ productSuggestions: true });
    expect((await status(off)).body.data).toEqual({ productSuggestions: false });
    expect((await request(app.getHttpServer()).get('/api/v1/ai/status')).status).toBe(401);
  });

  it("suggests fields to any role, offering and accepting only this shop's categories, and stores nothing", async () => {
    const rows = async () =>
      (await admin.query(
        `SELECT (SELECT count(*) FROM products WHERE tenant_id = $1)::int
              + (SELECT count(*) FROM audit_log WHERE tenant_id = $1)::int
              + (SELECT count(*) FROM idempotency_keys WHERE tenant_id = $1)::int AS n`, [TENANT]))[0].n;
    const before = await rows();
    const res = await send(photo, token('cashier'));
    expect(res.status).toBe(200);
    expect(res.body.data).toEqual({
      name: 'Brake Fluid', nameTH: 'น้ำมันเบรก', brand: 'Bardahl', category: null, compat: null,
      unsure: ['name', 'nameTH', 'category', 'compat'],
    });
    expect(lastRequest!.format.properties.category.enum).toEqual(['หมวดร้านนี้', 'unknown']);
    expect(await rows()).toBe(before);
  });

  it('needs a login and an enrolled device', async () => {
    expect((await request(app.getHttpServer()).post(PATH).set('Content-Type', 'image/jpeg').send(photo)).status).toBe(401);
    const res = await send(photo, token('owner', false));
    expect([res.status, res.body.error.code]).toEqual([403, 'DEVICE_REQUIRED']);
  });

  it('refuses a non-image, a wrong Content-Type and a body over 3 MB', async () => {
    const code = async (r: request.Test) => { const x = await r; return `${x.status} ${x.body.error.code}`; };
    expect(await code(send(Buffer.from('not an image')))).toBe('400 PRODUCT_IMAGE_INVALID');
    expect(await code(send(photo, token(), 'image/heic'))).toBe('400 PRODUCT_IMAGE_INVALID');
    expect(await code(send(Buffer.alloc(3 * 1024 * 1024 + 1)))).toBe('413 PRODUCT_IMAGE_TOO_LARGE');
  });

  it('takes several photos as JSON in one model call, behind the same guards', async () => {
    const post = (body: object, t?: string, target = app) => {
      const r = request(target.getHttpServer()).post(PATH);
      return (t ? r.set('Authorization', `Bearer ${t}`) : r).send(body);
    };
    const code = async (r: request.Test) => { const x = await r; return `${x.status} ${x.body.error.code}`; };
    const b64 = photo.toString('base64');
    const res = await post({ photos: [b64, b64, b64, b64] }, token());
    expect([res.status, res.body.data.brand]).toEqual([200, 'Bardahl']);
    expect(lastRequest!.messages[1].images).toHaveLength(4);
    expect(await code(post({ photos: [] }, token()))).toBe('400 PRODUCT_IMAGE_INVALID');
    expect(await code(post({ photos: [b64, 'bm90IGFuIGltYWdl'] }, token()))).toBe('400 PRODUCT_IMAGE_INVALID');
    // Over Nest's own 100 KB: still the guard's and the handler's answer, not a 413.
    const big = { photos: ['A'.repeat(1024 * 1024)] };
    expect((await post(big)).status).toBe(401);
    expect(await code(post(big, token('owner', false)))).toBe('403 DEVICE_REQUIRED');
    expect(await code(post(big, token(), off))).toBe('503 AI_DISABLED');
  });

  it('answers 503 AI_DISABLED when it is off', async () => {
    const res = await send(photo, token(), 'image/jpeg', off);
    expect([res.status, res.body.error.code]).toEqual([503, 'AI_DISABLED']);
  });

  it('a cancelled request hangs up on the model and gives its place back', async () => {
    const { port } = app.getHttpServer().address() as AddressInfo;
    hold = true;
    const open = [0, 1].map(() => {
      const r = httpRequest({ port, host: '127.0.0.1', method: 'POST', path: PATH, headers: { authorization: `Bearer ${token()}`, 'content-type': 'image/jpeg', 'content-length': photo.length } });
      r.on('error', () => undefined);
      r.end(photo);
      return r;
    });
    await vi.waitFor(() => expect(held).toBe(2), 5000);
    const busy = await send(photo);
    expect([busy.status, busy.body.error.code]).toEqual([503, 'AI_BUSY']);
    open.forEach((r) => r.destroy());
    await vi.waitFor(() => expect(hungUp).toBeGreaterThanOrEqual(2), 5000);
    hold = false;
    expect((await send(photo)).status).toBe(200);
  });

  it('allows 30 photos a minute per shop, then 429 with Retry-After', async () => {
    const codes: number[] = [];
    let last: request.Response | undefined;
    // Two windows' worth, so a minute boundary in the middle cannot hide the limit.
    for (let i = 0; i < 61 && last?.status !== 429; i++) {
      last = await send(Buffer.from('x'));
      codes.push(last.status);
    }
    expect(codes.at(-1)).toBe(429);
    expect(Number(last!.headers['retry-after'])).toBeGreaterThan(0);
  });
});
