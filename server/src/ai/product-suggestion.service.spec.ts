import { createServer, type IncomingMessage, type Server, type ServerResponse } from 'node:http';
import type { AddressInfo } from 'node:net';
import sharp from 'sharp';
import { afterEach, beforeAll, describe, expect, it, vi } from 'vitest';
import type { AppConfig } from '../config/config.js';
import { IMAGE_SLOT_MAX_WAITING, withImageSlot } from '../product-images/image-pipeline.js';
import { AI_MAX_IN_FLIGHT, ProductSuggestionService } from './product-suggestion.service.js';

const SECRET_TEXT = 'TEXT-READ-FROM-PHOTO';
const good = {
  name_en: 'Brake Fluid', name_th: 'น้ำมันเบรก', name_th_printed: true,
  brand: 'Bardahl', category: 'เบรก', compat: null, compat_printed: false, part_no: null, barcode: null, unsure: [],
};

let photo: Buffer;
let server: Server | undefined;
const warn = vi.fn();

beforeAll(async () => {
  photo = await sharp({ create: { width: 2000, height: 1000, channels: 3, background: '#a33' } })
    .jpeg()
    .withMetadata({ orientation: 6 })
    .toBuffer();
});
afterEach(async () => {
  warn.mockClear();
  server?.closeAllConnections();
  await new Promise((r) => (server ? server.close(r) : r(null)));
  server = undefined;
});

async function ollama(handler: (req: IncomingMessage, res: ServerResponse) => void): Promise<string> {
  server = createServer(handler);
  await new Promise<void>((r) => server!.listen(0, '127.0.0.1', r));
  return `http://127.0.0.1:${(server.address() as AddressInfo).port}`;
}
const listed = async () => ({ categories: [{ name: 'เบรก' }], fromCache: true });
const service = (baseUrl?: string, timeoutMs = 2000, listCached: () => Promise<unknown> = listed) =>
  new ProductSuggestionService(
    { ai: baseUrl ? { baseUrl, model: 'm', timeoutMs } : undefined } as AppConfig,
    { warn } as never,
    { listCached } as never,
  );
const reply = (content: string) => (_: IncomingMessage, res: ServerResponse) =>
  void res.end(JSON.stringify({ message: { content } }));
const refusal = async (p: Promise<unknown>) => {
  const err = await p.then(() => null, (e: unknown) => e as { getStatus(): number; getResponse(): { code: string } });
  return err ? `${err.getStatus()} ${err.getResponse().code}` : 'no error';
};

describe('ProductSuggestionService', () => {
  it('sends an oriented, metadata-free JPEG of at most 1024 px and returns the checked answer', async () => {
    let body = '';
    const url = await ollama((req, res) => {
      req.on('data', (c) => (body += c));
      req.on('end', () => reply(JSON.stringify(good))(req, res));
    });
    expect(await service(url).suggest([photo])).toEqual({
      name: 'Brake Fluid', nameTH: 'น้ำมันเบรก', brand: 'Bardahl', category: 'เบรก', compat: null, unsure: ['compat'],
    });
    const sent = JSON.parse(body);
    expect(sent).toMatchObject({ model: 'm', stream: false, think: false });
    const meta = await sharp(Buffer.from(sent.messages[1].images[0], 'base64')).metadata();
    expect([meta.format, meta.width, meta.height, meta.exif]).toEqual(['jpeg', 512, 1024, undefined]);
  });

  it('off = 503 AI_DISABLED', async () => {
    expect(service().enabled).toBe(false);
    expect(await refusal(service().suggest([photo]))).toBe('503 AI_DISABLED');
  });

  it('refuses a file that is not an image before calling the model', async () => {
    const hit = vi.fn();
    const url = await ollama((_, res) => { hit(); res.end(); });
    expect(await refusal(service(url).suggest([Buffer.from('<svg/>')]))).toBe('400 PRODUCT_IMAGE_INVALID');
    expect(hit).not.toHaveBeenCalled();
  });

  it('sends several photos in one call, in order', async () => {
    const bodies: string[] = [];
    const url = await ollama((req, res) => {
      let body = '';
      req.on('data', (c) => (body += c));
      req.on('end', () => { bodies.push(body); reply(JSON.stringify(good))(req, res); });
    });
    const small = await sharp({ create: { width: 90, height: 60, channels: 3, background: '#3a3' } }).png().toBuffer();
    await service(url).suggest([photo, small, small, photo]);
    expect(bodies).toHaveLength(1);
    const images = JSON.parse(bodies[0]).messages[1].images as string[];
    const widths = await Promise.all(images.map(async (i) => (await sharp(Buffer.from(i, 'base64')).metadata()).width));
    expect(widths).toEqual([512, 90, 90, 512]);
  });

  it('one bad photo of several refuses them all, before calling the model', async () => {
    const hit = vi.fn();
    const url = await ollama((_, res) => { hit(); res.end(); });
    expect(await refusal(service(url).suggest([photo, Buffer.from('<svg/>')]))).toBe('400 PRODUCT_IMAGE_INVALID');
    expect(hit).not.toHaveBeenCalled();
  });

  it('several photos take one place at the image slot, not one each', async () => {
    const url = await ollama(reply(JSON.stringify(good)));
    let free: (() => void) | undefined;
    const busy = withImageSlot(() => new Promise<void>((r) => (free = r)));
    const running = service(url).suggest([photo, photo, photo, photo]);
    // The other waiting places are still there for uploads.
    const uploads = Array.from({ length: IMAGE_SLOT_MAX_WAITING - 1 }, () =>
      withImageSlot(async () => 'ok', { maxWaiting: IMAGE_SLOT_MAX_WAITING }),
    );
    const settled = Promise.allSettled(uploads);
    await vi.waitFor(() => expect(free).toBeDefined());
    free!();
    await busy;
    expect((await settled).map((r) => r.status)).toEqual(uploads.map(() => 'fulfilled'));
    expect((await running).name).toBe('Brake Fluid');
  });

  it('machine off, HTTP error, redirect, junk and an oversized answer = 503 AI_UNAVAILABLE', async () => {
    expect(await refusal(service('http://127.0.0.1:1').suggest([photo]))).toBe('503 AI_UNAVAILABLE');
    const handlers: ((req: IncomingMessage, res: ServerResponse) => void)[] = [
      (_, res) => { res.statusCode = 404; res.end(SECRET_TEXT); },
      (_, res) => { res.writeHead(302, { location: 'http://127.0.0.1:1/' }); res.end(); },
      reply(SECRET_TEXT),
      (_, res) => { res.end('not json'); },
      (_, res) => { res.end(SECRET_TEXT.repeat(10_000)); },
    ];
    for (const h of handlers) {
      const url = await ollama(h);
      expect(await refusal(service(url).suggest([photo]))).toBe('503 AI_UNAVAILABLE');
      server!.closeAllConnections();
      server!.close();
    }
    // Logged, but never with what the model answered.
    expect(warn).toHaveBeenCalledTimes(6);
    expect(JSON.stringify(warn.mock.calls)).not.toContain(SECRET_TEXT);
  });

  it('too slow = 504 AI_TIMEOUT, even when the headers came in time', async () => {
    const url = await ollama((_, res) => void res.write('{'));
    expect(await refusal(service(url, 150).suggest([photo]))).toBe('504 AI_TIMEOUT');
  });

  it(`refuses photo ${AI_MAX_IN_FLIGHT + 1} with 503 AI_BUSY and frees the place afterwards`, async () => {
    const url = await ollama(() => undefined);
    const s = service(url, 400);
    const running = Array.from({ length: AI_MAX_IN_FLIGHT }, () => refusal(s.suggest([photo])));
    expect(await refusal(s.suggest([photo]))).toBe('503 AI_BUSY');
    expect(await Promise.all(running)).toEqual(['504 AI_TIMEOUT', '504 AI_TIMEOUT']);
    expect(await refusal(s.suggest([photo]))).toBe('504 AI_TIMEOUT');
  });

  it('counts the wait for the image slot and the category lookup in the same deadline', async () => {
    const hit = vi.fn();
    const url = await ollama(() => hit());
    let free!: () => void;
    const busy = withImageSlot(() => new Promise<void>((r) => (free = r)));
    const t = Date.now();
    expect(await refusal(service(url, 150).suggest([photo]))).toBe('504 AI_TIMEOUT');
    free();
    await busy;
    expect(await refusal(service(url, 300, () => new Promise(() => undefined)).suggest([photo]))).toBe('504 AI_TIMEOUT');
    expect(Date.now() - t).toBeLessThan(1500);
    expect(hit).not.toHaveBeenCalled();
  });

  it('a closed request frees its place at once and hangs up on the model', async () => {
    const chats: IncomingMessage[] = [];
    let hungUp = 0;
    const url = await ollama((req, res) => {
      chats.push(req);
      res.on('close', () => hungUp++);
    });
    const s = service(url, 10_000);
    const closed = new AbortController();
    const running = Array.from({ length: AI_MAX_IN_FLIGHT }, () => refusal(s.suggest([photo], closed.signal)));
    await vi.waitFor(() => expect(chats).toHaveLength(AI_MAX_IN_FLIGHT));
    closed.abort();
    expect(await Promise.all(running)).toEqual(['499 CLIENT_CLOSED_REQUEST', '499 CLIENT_CLOSED_REQUEST']);
    await vi.waitFor(() => expect(hungUp).toBe(AI_MAX_IN_FLIGHT));
    // Closed before it started: the model is not asked. And the places are free again.
    expect(await refusal(s.suggest([photo], closed.signal))).toBe('499 CLIENT_CLOSED_REQUEST');
    expect(warn).not.toHaveBeenCalled();
    s.onModuleDestroy();
  });

  it('after giving up it lets the model finish loading, once, through /api/chat', async () => {
    const asked: { url?: string; body: { messages: unknown[]; keep_alive: string; options: object } }[] = [];
    const url = await ollama((req) => {
      let body = '';
      req.on('data', (c) => (body += c));
      req.on('end', () => asked.push({ url: req.url, body: JSON.parse(body) }));
    });
    const s = service(url, 250);
    await Promise.all([refusal(s.suggest([photo])), refusal(s.suggest([photo]))]);
    await vi.waitFor(() => expect(asked).toHaveLength(3));
    await new Promise((r) => setTimeout(r, 100));
    expect(asked).toHaveLength(3);
    expect(new Set(asked.map((a) => a.url))).toEqual(new Set(['/api/chat']));
    const [photoCall, load] = [asked[0].body, asked[2].body];
    expect(load.messages).toEqual([]);
    // A different num_ctx would make Ollama load the model a second time.
    expect(load.options).toMatchObject({ num_ctx: (photoCall.options as { num_ctx: number }).num_ctx });
    expect(load.keep_alive).toBe(photoCall.keep_alive);
    s.onModuleDestroy();
  });
});
