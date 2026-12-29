import {
  HttpException,
  HttpStatus,
  Inject,
  Injectable,
  type OnModuleDestroy,
  type OnModuleInit,
} from '@nestjs/common';
import type { Logger } from 'pino';
import { APP_CONFIG, type AiConfig, type AppConfig } from '../config/config.js';
import { LOGGER } from '../infra/logger.provider.js';
import {
  IMAGE_SLOT_MAX_WAITING,
  processAiPhoto,
} from '../product-images/image-pipeline.js';
import { CategoriesService } from '../products/categories.service.js';
import { askGemini, readGemini } from './gemini.js';
import {
  parseSuggestion,
  promptCategories,
  suggestionPrompt,
  suggestionSchema,
  type ProductSuggestion,
} from './product-suggestion.js';

/** Requests one api process has at the model (or on the way there) at a time. */
export const AI_MAX_IN_FLIGHT = 2;
const AI_BUSY_RETRY_AFTER_SECONDS = 5;
/** Google's shortest limit is per minute; it documents no `Retry-After`. */
const QUOTA_RETRY_AFTER_SECONDS = 60;
/** `num_predict` 400 is ~2 KB; anything near this is not the answer we asked for. */
const MAX_RESPONSE_BYTES = 64 * 1024;
/** Holds the model in GPU memory between the photos of one stock-entry session. */
const KEEP_ALIVE = '30m';
/** Shared by every call: another value makes Ollama load the model again. */
const NUM_CTX = 4096;
const LOAD_TIMEOUT_MS = 60_000;

function refusal(
  status: HttpStatus,
  code: string,
  message: string,
  retryAfter?: number,
): HttpException {
  return new HttpException(
    { code, message, ...(retryAfter === undefined ? {} : { retryAfter }) },
    status,
  );
}

// agent ร่าง — owner approval (every Thai sentence below)
export const aiDisabled = () =>
  refusal(HttpStatus.SERVICE_UNAVAILABLE, 'AI_DISABLED', 'ร้านนี้ยังไม่ได้เปิดใช้ AI ช่วยกรอก กรุณากรอกเอง');
const aiBusy = () =>
  refusal(
    HttpStatus.SERVICE_UNAVAILABLE,
    'AI_BUSY',
    'AI กำลังอ่านรูปอื่นอยู่ กรุณารอสักครู่',
    AI_BUSY_RETRY_AFTER_SECONDS,
  );
/** Same code as `aiBusy`. Starts with Thai, so the client shows it and not its own "another photo". */
const aiQuota = () =>
  refusal(
    HttpStatus.SERVICE_UNAVAILABLE,
    'AI_BUSY',
    'ใช้ AI ครบโควตาแล้ว กรุณารอสักครู่แล้วลองใหม่ ถ้ายังไม่ได้ให้กรอกเอง', // agent ร่าง — owner approval
    QUOTA_RETRY_AFTER_SECONDS,
  );
const aiUnavailable = () =>
  refusal(HttpStatus.SERVICE_UNAVAILABLE, 'AI_UNAVAILABLE', 'ตอนนี้ใช้ AI ไม่ได้ กรุณากรอกเอง');
const aiTimeout = () =>
  refusal(HttpStatus.GATEWAY_TIMEOUT, 'AI_TIMEOUT', 'AI ตอบช้าเกินไป กรุณากรอกเอง หรือลองใหม่');

/** nginx's 499. Nobody is left to read it; it only keeps a cancel out of the 5xx counts. */
const requestClosed = () =>
  new HttpException({ code: 'CLIENT_CLOSED_REQUEST', message: 'Client closed request' }, 499);

/**
 * Asks the configured Ollama server, or Google Gemini, what the photos of a product show. Here a photo
 * lives in memory only: no file, no row, and no log line carries it or the text the model read.
 */
@Injectable()
export class ProductSuggestionService implements OnModuleInit, OnModuleDestroy {
  private inFlight = 0;
  /** The background model load, when one is running. */
  private loading: AbortController | null = null;

  constructor(
    @Inject(APP_CONFIG) private readonly config: AppConfig,
    @Inject(LOGGER) private readonly logger: Logger,
    private readonly categories: CategoriesService,
  ) {}

  onModuleInit(): void {
    if (this.config.aiConfigError) {
      this.logger.warn({ reason: this.config.aiConfigError }, 'AI suggestion is OFF: bad configuration');
    }
  }

  onModuleDestroy(): void {
    this.loading?.abort();
  }

  get enabled(): boolean {
    return this.config.ai !== undefined;
  }

  /**
   * `AI_TIMEOUT_MS` runs from here and covers everything — the image queue, the category lookup
   * and the model — so the answer is ours before nginx gives up at 30 s. `closed` aborts when
   * the client hangs up. Either one frees the place at once and hangs up on the model.
   */
  async suggest(photos: Buffer[], closed?: AbortSignal): Promise<ProductSuggestion> {
    const ai = this.config.ai;
    if (!ai) throw aiDisabled();
    if (closed?.aborted) throw requestClosed();
    if (this.inFlight >= AI_MAX_IN_FLIGHT) throw aiBusy();
    this.inFlight++;
    const stop = new AbortController();
    const onClosed = () => stop.abort(requestClosed());
    closed?.addEventListener('abort', onClosed, { once: true });
    const deadline = setTimeout(() => {
      this.logger.warn({ timeoutMs: ai.timeoutMs }, 'AI suggestion timed out');
      stop.abort(aiTimeout());
    }, ai.timeoutMs);
    try {
      const jpegs: Buffer[] = [];
      // One after the other: one place at the image slot, and never two decoded photos in memory.
      for (const photo of photos) {
        jpegs.push(
          await until(
            stop.signal,
            processAiPhoto(photo, { maxWaiting: IMAGE_SLOT_MAX_WAITING, signal: stop.signal }),
          ),
        );
      }
      // Its transaction, if the cache misses, is over before the model is asked: no pooled
      // connection is held across the call.
      const { categories } = await until(stop.signal, this.categories.listCached());
      const offered = promptCategories(categories.map((c) => c.name));
      const answer = ai.apiKey
        ? await this.askGoogle(ai, jpegs, offered, stop.signal)
        : await this.ask(ai, jpegs, offered, stop.signal);
      const suggestion = parseSuggestion(answer, offered);
      if (!suggestion) throw this.unavailable('answer is not the JSON asked for');
      return suggestion;
    } finally {
      clearTimeout(deadline);
      closed?.removeEventListener('abort', onClosed);
      this.inFlight--;
    }
  }

  private post(ai: AiConfig, signal: AbortSignal, body: object): Promise<Response> {
    // The only path used: the gateway in front of the shop's Ollama lets nothing else through.
    return fetch(`${ai.baseUrl}/api/chat`, {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      redirect: 'error',
      signal,
      body: JSON.stringify({ model: ai.model, stream: false, keep_alive: KEEP_ALIVE, ...body }),
    });
  }

  /** One `POST /api/chat`; returns the model's text. */
  private async ask(
    ai: AiConfig,
    jpegs: Buffer[],
    categories: string[],
    signal: AbortSignal,
  ): Promise<string> {
    let body: string;
    try {
      const res = await this.post(ai, signal, {
        think: false,
        format: suggestionSchema(categories),
        options: { temperature: 0, num_ctx: NUM_CTX, num_predict: 400 },
        messages: [
          { role: 'system', content: suggestionPrompt(categories) },
          { role: 'user', content: 'Fill the form.', images: jpegs.map((j) => j.toString('base64')) },
        ],
      });
      if (!res.ok) {
        await res.body?.cancel();
        throw this.unavailable(`HTTP ${res.status}`);
      }
      body = await readBounded(res);
    } catch (err) {
      if (signal.aborted) {
        this.finishLoading(ai);
        throw signal.reason;
      }
      if (err instanceof HttpException) throw err;
      const cause = (err as { cause?: { code?: unknown } }).cause?.code;
      throw this.unavailable(typeof cause === 'string' ? cause : (err as Error).name);
    }
    try {
      const content = (JSON.parse(body) as { message?: { content?: unknown } }).message?.content;
      return typeof content === 'string' ? content : '';
    } catch {
      return '';
    }
  }

  /** The same question to Google; returns the model's text. */
  private async askGoogle(
    ai: AiConfig,
    jpegs: Buffer[],
    categories: string[],
    signal: AbortSignal,
  ): Promise<string> {
    let status: number;
    let body: string;
    try {
      const res = await askGemini(ai, jpegs, categories, signal);
      status = res.status;
      body = await readBounded(res);
    } catch (err) {
      if (signal.aborted) throw signal.reason;
      const cause = (err as { cause?: { code?: unknown } }).cause?.code;
      throw this.unavailable(typeof cause === 'string' ? cause : (err as Error).name);
    }
    const answer = readGemini(status, body);
    if ('text' in answer) return answer.text;
    const failed = this.unavailable(answer.reason);
    throw status === 429 ? aiQuota() : failed;
  }

  /**
   * Hanging up while Ollama is still loading the model throws the load away, so every retry
   * would start from zero. A chat without messages only loads (and is a no-op when loaded):
   * one runs on in the background, and the next photo finds the model ready.
   */
  private finishLoading(ai: AiConfig): void {
    if (this.loading) return;
    const load = (this.loading = new AbortController());
    const timer = setTimeout(() => load.abort(), LOAD_TIMEOUT_MS);
    timer.unref();
    this.post(ai, load.signal, { messages: [], options: { num_ctx: NUM_CTX } })
      .then((res) => res.body?.cancel())
      .catch(() => undefined) // the machine is off; the request it follows has said so
      .finally(() => {
        clearTimeout(timer);
        this.loading = null;
      });
  }

  /** `reason` is a status or error code of ours, never text from the photo or the model. */
  private unavailable(reason: string): HttpException {
    this.logger.warn({ reason }, 'AI suggestion failed');
    return aiUnavailable();
  }
}

/** `work`, or the reason `signal` aborts with, whichever is first. */
function until<T>(signal: AbortSignal, work: Promise<T>): Promise<T> {
  return new Promise<T>((resolve, reject) => {
    signal.addEventListener('abort', () => reject(signal.reason), { once: true });
    if (signal.aborted) reject(signal.reason);
    work.then(resolve, reject);
  });
}

async function readBounded(res: Response): Promise<string> {
  const chunks: Uint8Array[] = [];
  let size = 0;
  for await (const chunk of res.body ?? []) {
    size += chunk.length;
    if (size > MAX_RESPONSE_BYTES) throw new Error('response too large');
    chunks.push(chunk);
  }
  return Buffer.concat(chunks).toString('utf8');
}
