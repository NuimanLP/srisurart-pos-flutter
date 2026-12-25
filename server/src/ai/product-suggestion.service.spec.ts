import { createServer, type IncomingMessage, type Server, type ServerResponse } from 'node:http';
import type { AddressInfo } from 'node:net';
import sharp from 'sharp';
import { afterEach, beforeAll, describe, expect, it, vi } from 'vitest';
import type { AppConfig } from '../config/config.js';
import { AI_MAX_IN_FLIGHT, ProductSuggestionService } from './product-suggestion.service.js';

const SECRET_TEXT = 'TEXT-READ-FROM-PHOTO';
const good = {
  name_en: 'Brake Fluid', name_th: 'น้ำมันเบรก', name_th_printed: true,
  brand: 'Bardahl', category: 'เบรก', part_no: null, barcode: null, unsure: [],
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
const service = (baseUrl?: string, timeoutMs = 2000) =>
  new ProductSuggestionService(
    { ai: baseUrl ? { baseUrl, model: 'm', timeoutMs } : undefined } as AppConfig,
    { warn } as never,
    { listCached: async () => ({ categories: [{ name: 'เบรก' }], fromCache: true }) } as never,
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
    expect(await service(url).suggest(photo)).toEqual({
      name: 'Brake Fluid', nameTH: 'น้ำมันเบรก', brand: 'Bardahl', category: 'เบรก', unsure: [],
    });
    const sent = JSON.parse(body);
    expect(sent).toMatchObject({ model: 'm', stream: false, think: false });
    const meta = await sharp(Buffer.from(sent.messages[1].images[0], 'base64')).metadata();
    expect([meta.format, meta.width, meta.height, meta.exif]).toEqual(['jpeg', 512, 1024, undefined]);
  });

  it('off = 503 AI_DISABLED', async () => {
    expect(service().enabled).toBe(false);
    expect(await refusal(service().suggest(photo))).toBe('503 AI_DISABLED');
  });

  it('refuses a file that is not an image before calling the model', async () => {
    const hit = vi.fn();
    const url = await ollama((_, res) => { hit(); res.end(); });
    expect(await refusal(service(url).suggest(Buffer.from('<svg/>')))).toBe('400 PRODUCT_IMAGE_INVALID');
    expect(hit).not.toHaveBeenCalled();
  });

  it('machine off, HTTP error, redirect, junk and an oversized answer = 503 AI_UNAVAILABLE', async () => {
    expect(await refusal(service('http://127.0.0.1:1').suggest(photo))).toBe('503 AI_UNAVAILABLE');
    const handlers: ((req: IncomingMessage, res: ServerResponse) => void)[] = [
      (_, res) => { res.statusCode = 404; res.end(SECRET_TEXT); },
      (_, res) => { res.writeHead(302, { location: 'http://127.0.0.1:1/' }); res.end(); },
      reply(SECRET_TEXT),
      (_, res) => { res.end('not json'); },
      (_, res) => { res.end(SECRET_TEXT.repeat(10_000)); },
    ];
    for (const h of handlers) {
      const url = await ollama(h);
      expect(await refusal(service(url).suggest(photo))).toBe('503 AI_UNAVAILABLE');
      server!.closeAllConnections();
      server!.close();
    }
    // Logged, but never with what the model answered.
    expect(warn).toHaveBeenCalledTimes(6);
    expect(JSON.stringify(warn.mock.calls)).not.toContain(SECRET_TEXT);
  });

  it('too slow = 504 AI_TIMEOUT, even when the headers came in time', async () => {
    const url = await ollama((_, res) => void res.write('{'));
    expect(await refusal(service(url, 150).suggest(photo))).toBe('504 AI_TIMEOUT');
  });

  it(`refuses photo ${AI_MAX_IN_FLIGHT + 1} with 503 AI_BUSY and frees the place afterwards`, async () => {
    const url = await ollama(() => undefined);
    const s = service(url, 400);
    const running = Array.from({ length: AI_MAX_IN_FLIGHT }, () => refusal(s.suggest(photo)));
    expect(await refusal(s.suggest(photo))).toBe('503 AI_BUSY');
    expect(await Promise.all(running)).toEqual(['504 AI_TIMEOUT', '504 AI_TIMEOUT']);
    expect(await refusal(s.suggest(photo))).toBe('504 AI_TIMEOUT');
  });
});
