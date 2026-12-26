import {
  BadRequestException,
  Body,
  Controller,
  Get,
  HttpCode,
  Param,
  Post,
  Query,
  Req,
  Res,
  UseGuards,
} from '@nestjs/common';
import type { Request, Response } from 'express';
import { RequireDeviceRole } from '../common/decorators/device-role.decorator.js';
import { TenantGuard } from '../common/guards/tenant.guard.js';
import { ParseUuidPipe } from '../common/parse-uuid.pipe.js';
import { clientIp } from '../common/client-ip.js';
import { DeviceRoleForbiddenException } from '../common/device-role-forbidden.exception.js';
import { idempotencyParamsOf } from '../idempotency/idempotency.runner.js';
import { IdempotencyService } from '../idempotency/idempotency.service.js';
import { Paginated, pageParams } from '../common/paginated.js';
import { QuoteSaleService, type QuoteSaleResult } from './quote-sale.service.js';
import { parseCreateSale, parseSaleQuoteId } from './sales.dto.js';
import { SalesService, type CreateSaleResult } from './sales.service.js';
import {
  SaleReadsService,
  type SaleOutcome,
  type SaleWithItems,
} from './sale-reads.service.js';
import { VoidService, type VoidActor } from './void.service.js';

/** What `TenantGuard` attaches once the token has been verified. */
interface AuthenticatedRequest extends Request {
  user: {
    userId: string;
    tenantId: string;
    role?: string;
    deviceId?: string;
    deviceRole?: string;
  };
}

@Controller('sales')
@UseGuards(TenantGuard)
export class SalesController {
  constructor(
    private readonly sales: SalesService,
    private readonly reads: SaleReadsService,
    private readonly voids: VoidService,
    private readonly quoteSales: QuoteSaleService,
    private readonly idempotency: IdempotencyService,
  ) {}

  /**
   * `pos` only (ADR-0004: anything that touches the cash drawer happens on the
   * selling machine) and idempotent by force — a retry after a timeout must not
   * ring the bill up twice, because the receipt has already been printed.
   *
   * An optional `quoteId` sells the cart against that quote and marks it converted in
   * the same transaction (#27, owner 2026-10-03) — see `QuoteSaleService`.
   */
  @Post()
  @RequireDeviceRole('pos')
  create(
    @Body() body: unknown,
    @Req() req: AuthenticatedRequest,
    @Res({ passthrough: true }) res: Response,
  ): Promise<CreateSaleResult | QuoteSaleResult> {
    return this.idempotency.runIdempotent(
      idempotencyParamsOf(req, 201),
      res,
      () => {
        // A `pos` token always carries `did` — the guard refuses this route otherwise —
        // but the receipt number depends on it, so it is checked rather than asserted.
        if (!req.user.deviceId) {
          throw new DeviceRoleForbiddenException();
        }
        const actor = {
          userId: req.user.userId,
          deviceId: req.user.deviceId,
        };
        const quoteId = parseSaleQuoteId(body);
        const sale = parseCreateSale(body);
        return quoteId === null
          ? this.sales.create(sale, actor)
          : this.quoteSales.sell(quoteId, sale, actor);
      },
    );
  }

  /** Both device roles: reading a bill does not touch the drawer (ADR-0004). */
  @Get()
  async list(
    @Query('search') search?: string,
    @Query('receiptNo') receiptNo?: string,
    @Query('from') from?: string,
    @Query('to') to?: string,
    @Query('page') page?: string,
    @Query('limit') limit?: string,
  ): Promise<Paginated<SaleWithItems>> {
    const { page: p, limit: l } = pageParams(page, limit);
    const { items, total } = await this.reads.list({
      search,
      receiptNo,
      from: isoDate(from, 'from'),
      to: isoDate(to, 'to'),
      page: p,
      limit: l,
    });
    return new Paginated(items, { total, page: p, limit: l });
  }

  @Get(':id')
  byId(@Param('id', ParseUuidPipe) id: string): Promise<SaleWithItems> {
    return this.reads.byId(id);
  }

  /** Per line, how much has already been credited back — the Returns screen's guard. */
  @Get(':id/refunded-qty')
  refundedQty(@Param('id', ParseUuidPipe) id: string): Promise<Record<string, number>> {
    return this.reads.refundedQty(id);
  }

  /**
   * What became of a bill whose answer was lost, for good. `pos` only, and sent under the
   * lost request's OWN `Idempotency-Key` — that key is the lock and the tombstone:
   *
   *  - the bill is still being written: this waits for it, then `503 IDEMPOTENCY_KEY_IN_FLIGHT`;
   *  - it was written: the key is taken, and the bill is here to read;
   *  - it was not: this call takes the key, so a `POST /sales` that arrives later is refused
   *    (`409 IDEMPOTENCY_KEY_REUSED`) and `recorded: false` stays true.
   *
   * The bill is looked for by its id in every case, never answered from the stored reply: its
   * key row may be gone (24 h) although the bill stands, and it may have been voided since.
   */
  @Post(':id/settle')
  @HttpCode(200)
  @RequireDeviceRole('pos')
  settle(
    @Param('id', ParseUuidPipe) id: string,
    @Req() req: AuthenticatedRequest,
    @Res({ passthrough: true }) res: Response,
  ): Promise<SaleOutcome> {
    return this.idempotency.runIdempotent(
      idempotencyParamsOf(req, 200),
      res,
      () => this.reads.outcome(id, true),
      (sameRequest) => this.reads.outcome(id, sameRequest),
    );
  }

  /**
   * `pos` device only. Restores stock, marks the bill void and
   * writes an audit row. Voiding twice, voiding a bill that already has a credit
   * note against it, or voiding a bill that is not from this device's open shift
   * (#94 — a credit note undoes that one), is refused.
   */
  @Post(':id/void')
  @HttpCode(200)
  @RequireDeviceRole('pos')
  async voidSale(
    @Param('id', ParseUuidPipe) id: string,
    @Body() body: unknown,
    @Req() req: AuthenticatedRequest,
    @Res({ passthrough: true }) res: Response,
  ): Promise<SaleWithItems> {
    return this.idempotency.runIdempotent(
      idempotencyParamsOf(req, 200),
      res,
      () => this.voids.void(id, voidActorOf(req, body)),
    );
  }
}

/** Who is voiding: the token's user, role and device, plus the non-empty reason. */
function voidActorOf(req: AuthenticatedRequest, body: unknown): VoidActor {
  // A `pos` token always carries `did` — the guard refuses this route otherwise — but the
  // audit rows depend on it, so it is checked rather than asserted.
  if (!req.user.deviceId) {
    throw new DeviceRoleForbiddenException();
  }
  const reason = (body as { reason?: unknown })?.reason;
  if (typeof reason !== 'string' || reason.trim() === '') {
    throw new BadRequestException('Void reason is required');
  }
  return {
    userId: req.user.userId,
    role: req.user.role,
    deviceId: req.user.deviceId,
    reason: reason.trim(),
    ip: clientIp(req) ?? undefined,
  };
}

function isoDate(raw: string | undefined, field: string): string | undefined {
  if (raw === undefined || raw === '') return undefined;
  if (Number.isNaN(Date.parse(raw))) {
    throw new BadRequestException(`${field} must be an ISO-8601 timestamp`);
  }
  return raw;
}
