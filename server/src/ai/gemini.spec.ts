import { createServer, type IncomingMessage, type Server, type ServerResponse } from 'node:http';
import type { AddressInfo } from 'node:net';
import sharp from 'sharp';
import { afterEach, beforeAll, describe, expect, it, vi } from 'vitest';
import { parseAiConfig, type AppConfig } from '../config/config.js';
import { ProductSuggestionService } from './product-suggestion.service.js';

const KEY = 'fake-key-for-tests';
const PHOTO_TEXT = 'TEXT-READ-FROM-PHOTO';
const good = {
  name_en: 'Brake Fluid', name_th: 'น้ำมันเบรก', name_th_printed: true,
  brand: 'Bardahl', category: 'เบรก', compat: null, compat_printed: false, part_no: null, barcode: null, unsure: [],
};

type Handler = (req: IncomingMessage, res: ServerResponse) => void;
let photo: Buffer;
let server: Server | undefined;
const warn = vi.fn();

beforeAll(async () => {
  photo = await sharp({ create: { width: 2000, height: 1000, channels: 3, background: '#a33' } }).jpeg().toBuffer();
});
afterEach(async () => {
  // Whatever happened, neither the key nor what the model read is in a log line.
  expect(JSON.stringify(warn.mock.calls)).not.toMatch(new RegExp(`${KEY}|${PHOTO_TEXT}`));
  warn.mockClear();
  server?.closeAllConnections();
  await new Promise((r) => (server ? server.close(r) : r(null)));
  server = undefined;
});

/** A service that talks to a local stand-in for Google; the real host cannot be configured. */
async function gemini(handler: Handler, timeoutMs = 2000): Promise<ProductSuggestionService> {
  server = createServer(handler);
  await new Promise<void>((r) => server!.listen(0, '127.0.0.1', r));
  const baseUrl = `http://127.0.0.1:${(server.address() as AddressInfo).port}`;
  return new ProductSuggestionService(
    { ai: { ...parseAiConfig({ AI_GEMINI_API_KEY: KEY }).ai!, baseUrl, timeoutMs } } as AppConfig,
    { warn } as never,
    { listCached: async () => ({ categories: [{ name: 'เบรก' }], fromCache: true }) } as never,
  );
}
const generated = (text: string, finishReason = 'STOP') => ({
  candidates: [{ index: 0, finishReason, content: { role: 'model', parts: [{ text: text.slice(0, 9) }, { text: text.slice(9) }] } }],
});
const answer = (status: number, body: unknown): Handler => (_, res) => {
  res.statusCode = status;
  res.end(typeof body === 'string' ? body : JSON.stringify(body));
};
const refusal = async (p: Promise<unknown>): Promise<Record<string, unknown>> => {
  const err = await p.then(() => null, (e: unknown) => e as { getStatus(): number; getResponse(): Record<string, unknown> });
  expect(JSON.stringify(err?.getResponse())).not.toMatch(new RegExp(`${KEY}|${PHOTO_TEXT}`));
  return { status: err?.getStatus(), ...err?.getResponse() };
};

describe('Gemini provider', () => {
  it('sends one unstored request, with the key only in its header, and returns the checked answer', async () => {
    let body = '';
    let seen: IncomingMessage | undefined;
    const s = await gemini((req, res) => {
      seen = req;
      req.on('data', (c) => (body += c));
      req.on('end', () => answer(200, generated(JSON.stringify({ ...good, category: 'ของร้านอื่น' })))(req, res));
    });
    expect(await s.suggest([photo])).toEqual({
      name: 'Brake Fluid', nameTH: 'น้ำมันเบรก', brand: 'Bardahl', category: null, compat: null, unsure: ['category', 'compat'],
    });
    expect([seen!.method, seen!.url]).toEqual(['POST', '/v1beta/models/gemini-3.5-flash-lite:generateContent']);
    expect(seen!.headers['x-goog-api-key']).toBe(KEY);
    expect(body).not.toContain(KEY);
    const sent = JSON.parse(body);
    expect(sent.store).toBe(false);
    expect(sent.generationConfig).toMatchObject({
      temperature: 0,
      responseMimeType: 'application/json',
      thinkingConfig: { thinkingLevel: 'minimal' },
    });
    expect(sent.generationConfig.responseJsonSchema.properties.category.enum).toEqual(['เบรก', 'unknown']);
    expect(sent.systemInstruction.parts[0].text).toContain('เบรก');
    const image = sent.contents[0].parts[0].inlineData;
    expect(image.mimeType).toBe('image/jpeg');
    expect((await sharp(Buffer.from(image.data, 'base64')).metadata()).width).toBe(1024);
  });

  it('sends several photos of one product in one request, in order, before the question', async () => {
    const bodies: string[] = [];
    const s = await gemini((req, res) => {
      let body = '';
      req.on('data', (c) => (body += c));
      req.on('end', () => {
        bodies.push(body);
        answer(200, generated(JSON.stringify(good)))(req, res);
      });
    });
    const small = await sharp({ create: { width: 90, height: 60, channels: 3, background: '#3a3' } }).png().toBuffer();
    await s.suggest([photo, small, photo, small]);
    expect(bodies).toHaveLength(1);
    const parts = JSON.parse(bodies[0]).contents[0].parts as { text?: string; inlineData?: { data: string } }[];
    expect(parts).toHaveLength(5);
    expect(parts[4].text).toBe('Fill the form.');
    const widths = await Promise.all(
      parts.slice(0, 4).map(async (p) => (await sharp(Buffer.from(p.inlineData!.data, 'base64')).metadata()).width),
    );
    expect(widths).toEqual([1024, 90, 1024, 90]);
  });

  it('429 tells staff to wait or type it in', async () => {
    const s = await gemini(answer(429, { error: { code: 429, status: 'RESOURCE_EXHAUSTED', message: PHOTO_TEXT } }));
    const r = await refusal(s.suggest([photo]));
    // 503 is the status the shop's alerts expect from this route.
    expect(r).toMatchObject({ status: 503, code: 'AI_BUSY', retryAfter: 60 });
    // The client shows the server's sentence only when it starts with a Thai letter.
    expect(r.message).toMatch(/^[ก-ฮเ-ไ].*รอ.*ถ้ายังไม่ได้.*กรอกเอง/);
    expect(warn).toHaveBeenCalledExactlyOnceWith({ reason: 'Gemini HTTP 429 RESOURCE_EXHAUSTED' }, expect.any(String));
  });

  it.each([
    [400, 'INVALID_ARGUMENT', [{ reason: 'API_KEY_INVALID' }]],
    [401, 'UNAUTHENTICATED', []],
    [403, 'PERMISSION_DENIED', []],
  ])('a refused key (HTTP %i) is AI_UNAVAILABLE and says so in the log', async (code, status, details) => {
    const s = await gemini(answer(code, { error: { code, status, details, message: KEY } }));
    expect(await refusal(s.suggest([photo]))).toMatchObject({ status: 503, code: 'AI_UNAVAILABLE' });
    expect(warn).toHaveBeenCalledExactlyOnceWith(
      { reason: `Gemini HTTP ${code} ${status}: check AI_GEMINI_API_KEY` },
      expect.any(String),
    );
  });

  const NOT_JSON = 'answer is not the JSON asked for';
  it.each([
    ['400', answer(400, { error: { status: 'INVALID_ARGUMENT', message: PHOTO_TEXT } }), 'Gemini HTTP 400 INVALID_ARGUMENT'],
    ['500', answer(500, { error: { status: 'INTERNAL' } }), 'Gemini HTTP 500 INTERNAL'],
    ['502 in HTML', answer(502, '<html>' + PHOTO_TEXT), 'Gemini HTTP 502'],
    ['a status that is not one', answer(400, { error: { status: `${KEY} ${PHOTO_TEXT}` } }), 'Gemini HTTP 400'],
    ['a blocked photo', answer(200, { promptFeedback: { blockReason: 'PROHIBITED_CONTENT' } }), 'Gemini gave no answer PROHIBITED_CONTENT'],
    ['a blocked answer', answer(200, { candidates: [{ finishReason: 'SAFETY' }] }), 'Gemini gave no answer SAFETY'],
    ['truncated', answer(200, generated(JSON.stringify(good), 'MAX_TOKENS')), 'Gemini gave no answer MAX_TOKENS'],
    ['not JSON', answer(200, PHOTO_TEXT), 'Gemini gave no answer'],
    ['null', answer(200, 'null'), 'Gemini gave no answer'],
    ['no parts', answer(200, { candidates: [{ finishReason: 'STOP' }] }), NOT_JSON],
    ['odd parts', answer(200, { candidates: [{ finishReason: 'STOP', content: { parts: [null, { text: 1 }] } }] }), NOT_JSON],
    ['prose', answer(200, generated(PHOTO_TEXT)), NOT_JSON],
    ['oversized', answer(200, PHOTO_TEXT.repeat(10_000)), 'Error'],
    ['a redirect', (_, res) => { res.writeHead(302, { location: 'http://127.0.0.1:1/' }); res.end(); }, 'TypeError'],
  ] as [string, Handler, string][])('%s = AI_UNAVAILABLE', async (_, handler, reason) => {
    const s = await gemini(handler);
    expect(await refusal(s.suggest([photo]))).toMatchObject({ status: 503, code: 'AI_UNAVAILABLE' });
    expect(warn).toHaveBeenCalledExactlyOnceWith({ reason }, expect.any(String));
  });

  it('too slow = AI_TIMEOUT, and nothing is sent afterwards', async () => {
    const hit = vi.fn();
    const s = await gemini((_, res) => { hit(); res.write('{'); }, 200);
    expect(await refusal(s.suggest([photo]))).toMatchObject({ status: 504, code: 'AI_TIMEOUT' });
    await new Promise((r) => setTimeout(r, 100));
    // The background model load is for Ollama only.
    expect(hit).toHaveBeenCalledOnce();
  });

  it('a closed request hangs up on Google', async () => {
    let hungUp = false;
    const hit = vi.fn();
    const s = await gemini((_, res) => { hit(); res.on('close', () => (hungUp = true)); });
    const closed = new AbortController();
    const running = refusal(s.suggest([photo], closed.signal));
    await vi.waitFor(() => expect(hit).toHaveBeenCalled());
    closed.abort();
    expect(await running).toMatchObject({ status: 499 });
    await vi.waitFor(() => expect(hungUp).toBe(true));
  });
});

describe('AI_GEMINI_API_KEY', () => {
  const ollama = { AI_OLLAMA_URL: 'http://192.0.2.7:11434', AI_OLLAMA_MODEL: 'gemma4:12b' };

  it('chooses Gemini at Google\'s own host, also when Ollama is set up', () => {
    const ai = {
      baseUrl: 'https://generativelanguage.googleapis.com',
      model: 'gemini-3.5-flash-lite',
      apiKey: KEY,
      timeoutMs: 25_000,
    };
    expect(parseAiConfig({ AI_GEMINI_API_KEY: KEY })).toEqual({ ai });
    expect(parseAiConfig({ ...ollama, AI_GEMINI_API_KEY: ` ${KEY}\r\n`, AI_TIMEOUT_MS: '9000' })).toEqual({
      ai: { ...ai, timeoutMs: 9000 },
    });
  });

  it('blank leaves Ollama as it was', () => {
    expect(parseAiConfig({ ...ollama, AI_GEMINI_API_KEY: ' \r\n' })).toEqual(parseAiConfig(ollama));
    expect(parseAiConfig({ AI_GEMINI_API_KEY: '' })).toEqual({});
  });

  it('a key that cannot be a header turns the feature off without being printed, and never means Ollama', () => {
    for (const bad of [`${KEY} x`, `${KEY}\nx`, `${KEY}ก`]) {
      const cfg = parseAiConfig({ ...ollama, AI_GEMINI_API_KEY: bad });
      expect(cfg.ai).toBeUndefined();
      expect(cfg.aiConfigError).toMatch(/^AI_GEMINI_API_KEY /);
      expect(cfg.aiConfigError).not.toContain(KEY);
    }
    expect(JSON.stringify(parseAiConfig({ AI_GEMINI_API_KEY: KEY, AI_TIMEOUT_MS: 'x' }))).not.toContain(KEY);
  });
});
