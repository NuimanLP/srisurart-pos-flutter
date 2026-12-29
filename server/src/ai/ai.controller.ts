import {
  Controller,
  Get,
  HttpCode,
  HttpException,
  HttpStatus,
  Post,
  Req,
  Res,
  UseGuards,
} from '@nestjs/common';
import type { Request, Response } from 'express';
import type { JwtVerifier } from '../auth/jwt-keys.service.js';
import { TenantGuard } from '../common/guards/tenant.guard.js';
import { productImageInvalid } from '../product-images/image-pipeline.js';
import { RateLimit } from '../rate-limit/rate-limit.decorator.js';
import type { ProductSuggestion } from './product-suggestion.js';
import { aiDisabled, ProductSuggestionService } from './product-suggestion.service.js';

/** `POST /ai/product-suggestions` as Express sees it under the global prefix (`app.setup.ts`). */
export const PRODUCT_SUGGESTION_ROUTE = '/api/v1/ai/product-suggestions';

/** Of the JSON body `{ "photos": [base64, …] }`. */
export const PRODUCT_SUGGESTION_BODY_LIMIT = '8mb';
const MAX_PHOTOS = 4;

/** The photos of one product: a raw body, i.e. an accepted image Content-Type, or 1 to 4 in JSON. */
function photosOf(body: unknown): Buffer[] {
  if (Buffer.isBuffer(body) && body.length > 0) return [body];
  const photos = (body as { photos?: unknown } | null | undefined)?.photos;
  if (!Array.isArray(photos) || photos.length === 0 || photos.length > MAX_PHOTOS) {
    throw productImageInvalid();
  }
  return photos.map((photo: unknown) => {
    if (typeof photo !== 'string' || photo === '') throw productImageInvalid();
    const bytes = Buffer.from(photo, 'base64');
    // Node skips what is not base64, so a bad string decodes to fewer bytes than its length says.
    const padding = photo.endsWith('==') ? 2 : photo.endsWith('=') ? 1 : 0;
    if (bytes.length !== (photo.length / 4) * 3 - padding) throw productImageInvalid();
    return bytes;
  });
}

/**
 * `app.setup.ts`: the photos are buffered only for a verified tenant access token of an
 * enrolled device — the same claims the handler requires.
 */
export function deviceTokenFromHeader(header: unknown, verifier: JwtVerifier): boolean {
  if (typeof header !== 'string' || !header.startsWith('Bearer ')) return false;
  try {
    const p = verifier.verify(header.substring(7), 'access');
    return p.aud === 'tenant' && !!p.tid && !!p.did;
  } catch {
    return false;
  }
}

/**
 * Typing aid for the add-product form (02_API_SCREENS.md §3.2.1). Writes nothing, so it takes
 * no `Idempotency-Key`: the client puts the answer in the form and saves through `POST /products`.
 */
@Controller('ai')
@UseGuards(TenantGuard)
export class AiController {
  constructor(private readonly suggestions: ProductSuggestionService) {}

  /** Whether the feature is configured — not whether the AI machine is awake right now. */
  @Get('status')
  status(): { productSuggestions: boolean } {
    return { productSuggestions: this.suggestions.enabled };
  }

  @Post('product-suggestions')
  @HttpCode(200)
  @RateLimit({ limit: 30, windowSec: 60 })
  suggest(
    @Req() req: Request & { user?: { deviceId?: string } },
    @Res({ passthrough: true }) res: Response,
  ): Promise<ProductSuggestion> {
    if (!req.user?.deviceId) {
      throw new HttpException(
        // agent ร่าง — owner approval
        { code: 'DEVICE_REQUIRED', message: 'ต้องลงทะเบียนเครื่องนี้ก่อนจึงใช้ AI ช่วยกรอกได้' },
        HttpStatus.FORBIDDEN,
      );
    }
    if (!this.suggestions.enabled) throw aiDisabled();
    const photos = photosOf(req.body);
    const closed = new AbortController();
    res.on('close', () => closed.abort());
    if (res.destroyed) closed.abort();
    return this.suggestions.suggest(photos, closed.signal);
  }
}
