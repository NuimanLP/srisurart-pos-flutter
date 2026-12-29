import { Body, Controller, Get, Module, Patch, Post, Put, Req, type INestApplication } from '@nestjs/common';
import { Test } from '@nestjs/testing';
import type { Request } from 'express';
import { generateKeyPairSync } from 'node:crypto';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import pino from 'pino';
import request from 'supertest';
import { afterAll, beforeAll, describe, expect, it } from 'vitest';
import { configureApp } from './app.setup.js';
import { signJwt } from './common/jwt.js';
import { APP_CONFIG, type AppConfig } from './config/config.js';
import { JwtSigner, JwtVerifier } from './auth/jwt-keys.service.js';

@Controller('probe')
class IpProbeController {
  @Get('ip')
  ip(@Req() req: Request) {
    return { ip: req.ip };
  }
}

@Module({ controllers: [IpProbeController] })
class ProbeModule {}

describe('configureApp trust proxy', () => {
  let app: INestApplication;

  beforeAll(async () => {
    const moduleRef = await Test.createTestingModule({ imports: [ProbeModule] }).compile();
    app = moduleRef.createNestApplication();
    await configureApp(app, pino({ level: 'silent' }));
  });

  afterAll(async () => {
    await app.close();
  });

  const ipFor = async (xff: string) =>
    (await request(app.getHttpServer()).get('/api/v1/probe/ip').set('X-Forwarded-For', xff))
      .body.data.ip;

  it('takes the entry nginx appended, not the one the client wrote', async () => {
    expect(await ipFor('1.1.1.1, 10.0.0.5')).toBe('10.0.0.5');
  });

  it('gives two clients behind the same nginx different addresses', async () => {
    expect(await ipFor('10.0.0.5')).not.toBe(await ipFor('10.0.0.6'));
  });
});

@Controller('platform/tenants/:id')
class ImportProbeController {
  @Post('import')
  import(@Body() body: { blob?: string }) {
    return { length: body?.blob?.length ?? 0 };
  }
}

@Controller('probe')
class BodyProbeController {
  @Post('body')
  body(@Body() body: { blob?: string }) {
    return { length: body?.blob?.length ?? 0 };
  }
}

const PLATFORM_SECRET = 'app-setup-spec-platform-secret';

@Module({
  controllers: [ImportProbeController, BodyProbeController],
  providers: [{ provide: APP_CONFIG, useValue: { jwtPlatformSecret: PLATFORM_SECRET, corsOrigins: [] } }],
})
class BodyProbeModule {}

// #185 / review of #244: the import route's 10 MiB parser, and the envelope for oversize bodies.
describe('configureApp body limits', () => {
  let app: INestApplication;
  const big = { blob: 'x'.repeat(200 * 1024) };
  const platformToken = signJwt({ iss: 'srisurart-pos', aud: 'platform', sub: 'adm1', username: 'admin' }, PLATFORM_SECRET);
  const importPost = () => request(app.getHttpServer()).post('/api/v1/platform/tenants/t1/import');

  beforeAll(async () => {
    const moduleRef = await Test.createTestingModule({ imports: [BodyProbeModule] }).compile();
    app = moduleRef.createNestApplication();
    await configureApp(app, pino({ level: 'silent' }));
  });

  afterAll(async () => {
    await app.close();
  });

  it('parses a large import body that carries a verified platform token', async () => {
    const res = await importPost().set('Authorization', `Bearer ${platformToken}`).send(big);
    expect(res.status).toBe(201);
    expect(res.body.data.length).toBe(big.blob.length);
  });

  it('does not give an anonymous import the large limit, and answers 413 not 500', async () => {
    const res = await importPost().send(big);
    expect(res.status).toBe(413);
    expect(res.body.error.code).toBe('PAYLOAD_TOO_LARGE');
  });

  it('does not give an unverified bearer token the large limit', async () => {
    expect((await importPost().set('Authorization', 'Bearer x').send(big)).status).toBe(413);
    const forged = signJwt({ aud: 'platform', sub: 'adm1' }, 'not-the-secret');
    expect((await importPost().set('Authorization', `Bearer ${forged}`).send(big)).status).toBe(413);
    const tenantAudience = signJwt({ aud: 'tenant', sub: 'u1' }, PLATFORM_SECRET);
    expect((await importPost().set('Authorization', `Bearer ${tenantAudience}`).send(big)).status).toBe(413);
  });

  it('keeps every other route on the default limit and still parses its bodies', async () => {
    expect((await request(app.getHttpServer()).post('/api/v1/probe/body').set('Authorization', `Bearer ${platformToken}`).send(big)).status).toBe(413);
    const small = await request(app.getHttpServer()).post('/api/v1/probe/body').send({ blob: 'abc' });
    expect(small.status).toBe(201);
    expect(small.body.data.length).toBe(3);
  });
});

@Controller('backup')
class OwnerImportProbeController {
  @Post('import')
  import(@Body() body: { blob?: string }) {
    return { length: body?.blob?.length ?? 0 };
  }
}

const { publicKey: TENANT_PUB, privateKey: TENANT_PRIV } = generateKeyPairSync('rsa', {
  modulusLength: 2048,
  publicKeyEncoding: { type: 'spki', format: 'pem' },
  privateKeyEncoding: { type: 'pkcs8', format: 'pem' },
});

@Module({
  controllers: [OwnerImportProbeController],
  providers: [
    { provide: APP_CONFIG, useValue: { corsOrigins: [] } },
    { provide: JwtVerifier, useValue: new JwtVerifier({ jwtPublicKeys: [TENANT_PUB], jwtKeyId: 'key-1' } as AppConfig) },
  ],
})
class OwnerImportProbeModule {}

// Settings → กู้คืนข้อมูล: the owner's own import takes the same 10 MiB file, but only for a
// verified owner access token on an enrolled device.
describe('configureApp body limit for the owner import', () => {
  let app: INestApplication;
  const big = { blob: 'x'.repeat(200 * 1024) };
  const signer = new JwtSigner({ jwtPrivateKey: TENANT_PRIV, jwtKeyId: 'key-1' } as AppConfig);
  const token = (claims: Record<string, unknown>) =>
    signer.sign({ aud: 'tenant', sub: 'u1', jti: 'j1', typ: 'access', tid: 't1', role: 'owner', did: 'd1', ...claims } as never, '5m');
  const post = () => request(app.getHttpServer()).post('/api/v1/backup/import');

  beforeAll(async () => {
    const moduleRef = await Test.createTestingModule({ imports: [OwnerImportProbeModule] }).compile();
    app = moduleRef.createNestApplication();
    await configureApp(app, pino({ level: 'silent' }));
  });

  afterAll(async () => {
    await app.close();
  });

  it('parses a large body for an owner on an enrolled device', async () => {
    const res = await post().set('Authorization', `Bearer ${token({})}`).send(big);
    expect(res.status).toBe(201);
    expect(res.body.data.length).toBe(big.blob.length);
  });

  it('keeps everyone else on the default limit (413)', async () => {
    expect((await post().send(big)).status).toBe(413);
    expect((await post().set('Authorization', `Bearer ${token({ did: undefined })}`).send(big)).status).toBe(413);
    expect((await post().set('Authorization', `Bearer ${token({ role: 'cashier' })}`).send(big)).status).toBe(413);
    expect((await post().set('Authorization', `Bearer ${token({ typ: 'refresh' })}`).send(big)).status).toBe(413);
    const forged = signJwt({ aud: 'tenant', sub: 'u1', role: 'owner', tid: 't1', did: 'd1' } as never, 'hs-secret');
    expect((await post().set('Authorization', `Bearer ${forged}`).send(big)).status).toBe(413);
  });
});

@Controller('payment-accounts')
class PaymentAccountsProbeController {
  @Post()
  create(@Body() body: { blob?: string }) {
    return { length: body?.blob?.length ?? 0 };
  }

  @Patch(':id')
  update(@Body() body: { blob?: string }) {
    return { length: body?.blob?.length ?? 0 };
  }
}

@Controller('payment-accounts-other')
class NotPaymentAccountsProbeController {
  @Post()
  create(@Body() body: { blob?: string }) {
    return { length: body?.blob?.length ?? 0 };
  }
}

@Module({
  controllers: [PaymentAccountsProbeController, NotPaymentAccountsProbeController],
  providers: [
    { provide: APP_CONFIG, useValue: { corsOrigins: [] } },
    { provide: JwtVerifier, useValue: new JwtVerifier({ jwtPublicKeys: [TENANT_PUB], jwtKeyId: 'key-1' } as AppConfig) },
  ],
})
class PaymentAccountsProbeModule {}

// QR payment accounts: a QR image is ≈ 400 KB of base64, so these routes take 1 MB — only for a
// verified owner access token (no enrolled device needed), and nobody else.
describe('configureApp body limit for payment accounts', () => {
  let app: INestApplication;
  const image = { blob: 'x'.repeat(600 * 1024) };
  const tooBig = { blob: 'x'.repeat(1100 * 1024) };
  const signer = new JwtSigner({ jwtPrivateKey: TENANT_PRIV, jwtKeyId: 'key-1' } as AppConfig);
  const token = (claims: Record<string, unknown>) =>
    signer.sign({ aud: 'tenant', sub: 'u1', jti: 'j1', typ: 'access', tid: 't1', role: 'owner', ...claims } as never, '5m');
  const server = () => request(app.getHttpServer());

  beforeAll(async () => {
    const moduleRef = await Test.createTestingModule({ imports: [PaymentAccountsProbeModule] }).compile();
    app = moduleRef.createNestApplication();
    await configureApp(app, pino({ level: 'silent' }));
  });

  afterAll(async () => {
    await app.close();
  });

  it('parses a 600 KB body for an owner, on POST and on PATCH /:id, with no device', async () => {
    const auth = `Bearer ${token({})}`;
    const created = await server().post('/api/v1/payment-accounts').set('Authorization', auth).send(image);
    expect(created.status).toBe(201);
    expect(created.body.data.length).toBe(image.blob.length);
    const patched = await server()
      .patch('/api/v1/payment-accounts/0192f000-0000-7000-8000-000000000001')
      .set('Authorization', auth)
      .send(image);
    expect(patched.status).toBe(200);
    expect(patched.body.data.length).toBe(image.blob.length);
  });

  it('refuses more than 1 MB even for an owner (413)', async () => {
    const res = await server().post('/api/v1/payment-accounts').set('Authorization', `Bearer ${token({})}`).send(tooBig);
    expect(res.status).toBe(413);
  });

  it('keeps everyone else, and every other route, on the default limit (413)', async () => {
    const post = () => server().post('/api/v1/payment-accounts');
    expect((await post().send(image)).status).toBe(413);
    expect((await post().set('Authorization', `Bearer ${token({ role: 'cashier' })}`).send(image)).status).toBe(413);
    expect((await post().set('Authorization', `Bearer ${token({ typ: 'refresh' })}`).send(image)).status).toBe(413);
    expect((await post().set('Authorization', `Bearer ${token({ aud: 'platform' })}`).send(image)).status).toBe(413);
    const forged = signJwt({ aud: 'tenant', sub: 'u1', role: 'owner', tid: 't1' } as never, 'hs-secret');
    expect((await post().set('Authorization', `Bearer ${forged}`).send(image)).status).toBe(413);
    const other = await server()
      .post('/api/v1/payment-accounts-other')
      .set('Authorization', `Bearer ${token({})}`)
      .send(image);
    expect(other.status).toBe(413);
  });
});

@Controller('products/:id')
class ProductImageProbeController {
  @Put('image')
  put(@Req() req: Request) {
    return { raw: Buffer.isBuffer(req.body), length: Buffer.isBuffer(req.body) ? req.body.length : 0 };
  }
}

@Controller('backup')
class ZipImportProbeController {
  @Post('import')
  import(@Req() req: Request & { importZipFile?: string }) {
    return { zip: typeof req.importZipFile === 'string' };
  }
}

@Module({
  controllers: [ProductImageProbeController, ZipImportProbeController],
  providers: [
    { provide: APP_CONFIG, useValue: { corsOrigins: [] } },
    { provide: JwtVerifier, useValue: new JwtVerifier({ jwtPublicKeys: [TENANT_PUB], jwtKeyId: 'key-1' } as AppConfig) },
  ],
})
class ProductImageProbeModule {}

// Product images (contract §3/§4): `PUT /products/:id/image` reads a raw body of ≤ 3 MB, and
// the import routes stream a backup ZIP to disk — both only for a verified owner token.
describe('configureApp raw bodies: product image and backup ZIP', () => {
  let app: INestApplication;
  const signer = new JwtSigner({ jwtPrivateKey: TENANT_PRIV, jwtKeyId: 'key-1' } as AppConfig);
  const token = (claims: Record<string, unknown>) =>
    signer.sign({ aud: 'tenant', sub: 'u1', jti: 'j1', typ: 'access', tid: 't1', role: 'owner', did: 'd1', ...claims } as never, '5m');
  const put = () => request(app.getHttpServer()).put('/api/v1/products/0192f000-0000-7000-8000-000000000001/image');
  const jpegish = Buffer.concat([Buffer.from([0xff, 0xd8, 0xff]), Buffer.alloc(100 * 1024)]);
  const prevExportDir = process.env.EXPORT_DIR;
  let exportDir: string;

  beforeAll(async () => {
    exportDir = mkdtempSync(join(tmpdir(), 'app-setup-zip-'));
    process.env.EXPORT_DIR = exportDir;
    const moduleRef = await Test.createTestingModule({ imports: [ProductImageProbeModule] }).compile();
    app = moduleRef.createNestApplication();
    await configureApp(app, pino({ level: 'silent' }));
  });

  afterAll(async () => {
    await app.close();
    rmSync(exportDir, { recursive: true, force: true });
    if (prevExportDir === undefined) delete process.env.EXPORT_DIR;
    else process.env.EXPORT_DIR = prevExportDir;
  });

  it('gives an owner the image bytes as a Buffer, for each accepted type', async () => {
    for (const type of ['image/jpeg', 'image/png', 'image/webp']) {
      const res = await put().set('Authorization', `Bearer ${token({})}`).set('Content-Type', type).send(jpegish);
      expect(res.status).toBe(200);
      expect(res.body.data).toEqual({ raw: true, length: jpegish.length });
    }
  });

  it('answers 413 PRODUCT_IMAGE_TOO_LARGE past 3 MB', async () => {
    const res = await put()
      .set('Authorization', `Bearer ${token({})}`)
      .set('Content-Type', 'image/jpeg')
      .send(Buffer.alloc(3 * 1024 * 1024 + 1));
    expect(res.status).toBe(413);
    expect(res.body.error.code).toBe('PRODUCT_IMAGE_TOO_LARGE');
  });

  it('reads no body for anyone but a verified owner, nor for another content type', async () => {
    const anon = await put().set('Content-Type', 'image/jpeg').send(jpegish);
    expect(anon.body.data).toEqual({ raw: false, length: 0 });
    const cashier = await put().set('Authorization', `Bearer ${token({ role: 'cashier' })}`).set('Content-Type', 'image/jpeg').send(jpegish);
    expect(cashier.body.data).toEqual({ raw: false, length: 0 });
    const svg = await put().set('Authorization', `Bearer ${token({})}`).set('Content-Type', 'image/svg+xml').send('<svg/>');
    expect(svg.body.data).toEqual({ raw: false, length: 0 });
  });

  it('streams a ZIP to disk on the import route for an owner on an enrolled device only', async () => {
    const zip = Buffer.from('PK not really a zip, the service checks');
    const owner = await request(app.getHttpServer())
      .post('/api/v1/backup/import')
      .set('Authorization', `Bearer ${token({})}`)
      .set('Content-Type', 'application/zip')
      .send(zip);
    expect(owner.body.data).toEqual({ zip: true });
    const noDevice = await request(app.getHttpServer())
      .post('/api/v1/backup/import')
      .set('Authorization', `Bearer ${token({ did: undefined })}`)
      .set('Content-Type', 'application/zip')
      .send(zip);
    expect(noDevice.body.data).toEqual({ zip: false });
  });
});

@Controller('ai')
class AiProbeController {
  @Post('product-suggestions')
  suggest(@Req() req: Request) {
    return Buffer.isBuffer(req.body)
      ? { raw: req.body.length }
      : { photos: (req.body as { photos?: string[] } | undefined)?.photos?.map((p) => p.length) ?? null };
  }
}

const aiProbeModule = (ai?: object) => {
  @Module({
    controllers: [AiProbeController, BodyProbeController],
    providers: [
      { provide: APP_CONFIG, useValue: { corsOrigins: [], ai } },
      { provide: JwtVerifier, useValue: new JwtVerifier({ jwtPublicKeys: [TENANT_PUB], jwtKeyId: 'key-1' } as AppConfig) },
    ],
  })
  class AiProbeModule {}
  return AiProbeModule;
};

// AI field suggestion (02 §3.2.1): one raw photo ≤ 3 MB or `{ photos: [base64] }` ≤ 8 MB, read
// only for a verified token of an enrolled device while the feature is on.
describe('configureApp body of the AI suggestion', () => {
  const PATH = '/api/v1/ai/product-suggestions';
  const signer = new JwtSigner({ jwtPrivateKey: TENANT_PRIV, jwtKeyId: 'key-1' } as AppConfig);
  const token = (claims: Record<string, unknown> = {}) =>
    `Bearer ${signer.sign({ aud: 'tenant', sub: 'u1', jti: 'j1', typ: 'access', tid: 't1', role: 'cashier', did: 'd1', ...claims } as never, '5m')}`;
  const photos = (...mb: number[]) => ({ photos: mb.map((n) => 'A'.repeat(n * 1024 * 1024)) });
  let app: INestApplication;
  let off: INestApplication;
  let logged = '';

  beforeAll(async () => {
    const start = async (ai?: object) => {
      const a = (await Test.createTestingModule({ imports: [aiProbeModule(ai)] }).compile()).createNestApplication();
      await configureApp(a, pino({ level: 'trace' }, { write: (line: string) => void (logged += line) }));
      return a;
    };
    app = await start({});
    off = await start();
  });
  afterAll(async () => {
    await app.close();
    await off.close();
  });
  const post = (auth?: string, target = app) => {
    const r = request(target.getHttpServer()).post(PATH);
    return auth ? r.set('Authorization', auth) : r;
  };

  it('reads several photos as JSON, and still one raw photo', async () => {
    const json = await post(token()).send(photos(1, 2, 2, 2));
    expect(json.body.data).toEqual({ photos: [1, 2, 2, 2].map((n) => n * 1024 * 1024) });
    const raw = await post(token()).set('Content-Type', 'image/jpeg').send(Buffer.alloc(2 * 1024 * 1024));
    expect(raw.body.data).toEqual({ raw: 2 * 1024 * 1024 });
  });

  it('refuses more than 8 MB, and JSON that is none, without logging any of it', async () => {
    const big = await post(token()).send(photos(4, 4));
    expect([big.status, big.body.error.code]).toEqual([413, 'PRODUCT_IMAGE_TOO_LARGE']);
    const broken = await post(token()).set('Content-Type', 'application/json').send('{"photos":["SECRETPHOTO');
    expect([broken.status, broken.body.error.code]).toEqual([400, 'PRODUCT_IMAGE_INVALID']);
    expect(JSON.stringify(broken.body)).not.toContain('SECRETPHOTO');
    expect(logged).toContain(PATH);
    expect(logged).not.toContain('SECRETPHOTO');
  });

  it('reads nothing for anyone else, and leaves the answer to the guard instead of a 413', async () => {
    const forged = `Bearer ${signJwt({ aud: 'tenant', sub: 'u1', role: 'owner', tid: 't1', did: 'd1' } as never, 'hs-secret')}`;
    for (const auth of [undefined, forged, token({ did: undefined }), token({ typ: 'refresh' }), token({ aud: 'platform' })]) {
      const res = await post(auth).send(photos(1));
      expect([res.status, res.body.data]).toEqual([201, { photos: null }]);
    }
    expect((await post(token(), off).send(photos(1))).body.data).toEqual({ photos: null });
  });

  it('gives no other route the larger limit', async () => {
    const res = await request(app.getHttpServer()).post('/api/v1/probe/body').set('Authorization', token()).send(photos(1));
    expect(res.status).toBe(413);
  });
});

@Controller('cors-probe')
class CorsProbeController {
  @Get()
  ok() {
    return { ok: true };
  }
}

@Module({
  controllers: [CorsProbeController],
  providers: [{ provide: APP_CONFIG, useValue: { corsOrigins: ['https://shop.example'] } }],
})
class CorsProbeModule {}

// A disallowed Origin must never become a 5xx. The old throw reached Express's error handler
// *before* requestLogger and the metrics middleware, so those 500s were never logged or
// counted in http_requests_total — only nginx and the caller saw them. The browser enforces
// CORS by the missing ACAO header alone; there is no cookie auth, so nothing ambient leaks.
describe('configureApp CORS allowlist', () => {
  let app: INestApplication;
  const ACAO = 'access-control-allow-origin';
  const ACAC = 'access-control-allow-credentials';

  beforeAll(async () => {
    const moduleRef = await Test.createTestingModule({ imports: [CorsProbeModule] }).compile();
    app = moduleRef.createNestApplication();
    await configureApp(app, pino({ level: 'silent' }));
  });

  afterAll(async () => {
    await app.close();
  });

  it('serves a foreign origin normally, without an ACAO header', async () => {
    const res = await request(app.getHttpServer())
      .get('/api/v1/cors-probe')
      .set('Origin', 'https://evil.example');
    expect(res.status).toBe(200);
    expect(res.headers[ACAO]).toBeUndefined();
    expect(res.headers[ACAC]).toBeUndefined();
  });

  it('echoes an allowed origin', async () => {
    const res = await request(app.getHttpServer())
      .get('/api/v1/cors-probe')
      .set('Origin', 'https://shop.example');
    expect(res.status).toBe(200);
    expect(res.headers[ACAO]).toBe('https://shop.example');
    expect(res.headers[ACAC]).toBe('true');
  });

  it('answers a foreign-origin preflight without a 5xx or ACAO header', async () => {
    const res = await request(app.getHttpServer())
      .options('/api/v1/cors-probe')
      .set('Origin', 'https://evil.example')
      .set('Access-Control-Request-Method', 'POST');
    // No CORS headers at all: the cors middleware passes the OPTIONS on, and Nest has no
    // OPTIONS route, so it is a 404 — a 4xx the browser treats as a failed preflight.
    expect(res.status).toBe(404);
    expect(res.headers[ACAO]).toBeUndefined();
    expect(res.headers[ACAC]).toBeUndefined();
    expect(res.headers['access-control-allow-methods']).toBeUndefined();
  });

  // /sync/push sends X-Device-Token (sync_service.dart); a cross-origin web build's preflight
  // must allow it or the browser refuses the push with "Failed to fetch" and the outbox sticks.
  it('allows the headers the client sends on /sync/push in a preflight', async () => {
    const res = await request(app.getHttpServer())
      .options('/api/v1/cors-probe')
      .set('Origin', 'https://shop.example')
      .set('Access-Control-Request-Method', 'POST')
      .set('Access-Control-Request-Headers', 'authorization,content-type,idempotency-key,x-device-token');
    expect(res.status).toBe(204);
    const allowed = String(res.headers['access-control-allow-headers']).toLowerCase().split(',');
    for (const h of ['authorization', 'content-type', 'idempotency-key', 'x-device-token']) {
      expect(allowed).toContain(h);
    }
  });
});
