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

/**
 * `app.setup.ts`: the ≤ 3 MB photo is buffered only for a verified tenant access token of an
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
    // A Buffer only when the raw parser ran, i.e. an accepted image Content-Type.
    if (!Buffer.isBuffer(req.body) || req.body.length === 0) throw productImageInvalid();
    const closed = new AbortController();
    res.on('close', () => closed.abort());
    if (res.destroyed) closed.abort();
    return this.suggestions.suggest(req.body, closed.signal);
  }
}
