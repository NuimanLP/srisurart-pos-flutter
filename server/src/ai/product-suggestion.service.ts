import {
  HttpException,
  HttpStatus,
  Inject,
  Injectable,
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
import {
  parseSuggestion,
  promptCategories,
  suggestionPrompt,
  suggestionSchema,
  type ProductSuggestion,
} from './product-suggestion.js';

/** Photos one api process has at the model (or on the way there) at a time. */
export const AI_MAX_IN_FLIGHT = 2;
const AI_BUSY_RETRY_AFTER_SECONDS = 5;
/** `num_predict` 400 is ~2 KB; anything near this is not the answer we asked for. */
const MAX_RESPONSE_BYTES = 64 * 1024;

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
const aiUnavailable = () =>
  refusal(HttpStatus.SERVICE_UNAVAILABLE, 'AI_UNAVAILABLE', 'ติดต่อเครื่อง AI ไม่ได้ กรุณากรอกเอง');
const aiTimeout = () =>
  refusal(HttpStatus.GATEWAY_TIMEOUT, 'AI_TIMEOUT', 'AI ตอบช้าเกินไป กรุณากรอกเอง หรือลองใหม่');

/**
 * Asks the configured Ollama server what a product photo shows. The photo lives in memory only:
 * no file, no row, and no log line carries it or the text the model read from it.
 */
@Injectable()
export class ProductSuggestionService implements OnModuleInit {
  private inFlight = 0;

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

  get enabled(): boolean {
    return this.config.ai !== undefined;
  }

  async suggest(photo: Buffer): Promise<ProductSuggestion> {
    const ai = this.config.ai;
    if (!ai) throw aiDisabled();
    if (this.inFlight >= AI_MAX_IN_FLIGHT) throw aiBusy();
    this.inFlight++;
    try {
      const jpeg = await processAiPhoto(photo, { maxWaiting: IMAGE_SLOT_MAX_WAITING });
      // Its transaction, if the cache misses, is over before the model is asked: no pooled
      // connection is held across the call.
      const { categories } = await this.categories.listCached();
      const offered = promptCategories(categories.map((c) => c.name));
      const suggestion = parseSuggestion(await this.ask(ai, jpeg, offered), offered);
      if (!suggestion) throw this.unavailable('answer is not the JSON asked for');
      return suggestion;
    } finally {
      this.inFlight--;
    }
  }

  /** One `POST /api/chat`; returns the model's text. */
  private async ask(ai: AiConfig, jpeg: Buffer, categories: string[]): Promise<string> {
    let body: string;
    try {
      const res = await fetch(`${ai.baseUrl}/api/chat`, {
        method: 'POST',
        headers: { 'content-type': 'application/json' },
        redirect: 'error',
        signal: AbortSignal.timeout(ai.timeoutMs),
        body: JSON.stringify({
          model: ai.model,
          stream: false,
          think: false,
          keep_alive: '10m',
          format: suggestionSchema(categories),
          options: { temperature: 0, num_ctx: 4096, num_predict: 400 },
          messages: [
            { role: 'system', content: suggestionPrompt(categories) },
            { role: 'user', content: 'Fill the form.', images: [jpeg.toString('base64')] },
          ],
        }),
      });
      if (!res.ok) {
        await res.body?.cancel();
        throw this.unavailable(`HTTP ${res.status}`);
      }
      body = await readBounded(res);
    } catch (err) {
      if (err instanceof HttpException) throw err;
      if ((err as Error).name === 'TimeoutError') {
        this.logger.warn({ timeoutMs: ai.timeoutMs }, 'AI suggestion timed out');
        throw aiTimeout();
      }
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

  /** `reason` is a status or error code of ours, never text from the photo or the model. */
  private unavailable(reason: string): HttpException {
    this.logger.warn({ reason }, 'AI suggestion failed');
    return aiUnavailable();
  }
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
