import { BadRequestException } from '@nestjs/common';
import { toSatang } from '../common/money.js';
import { withoutNul } from '../common/unstorable-input.js';
import { optionalUuid, requiredUuid } from '../common/ids.js';

/** One line of a credit note as the client sends it, with money already in satang. */
export interface ReturnLine {
  productId: string;
  name: string;
  qty: number;
  priceSatang: number;
  /** How many of this product the original bill carried — the old app stores it. */
  originalQty: number | null;
}

/** A validated `POST /returns` body. */
export interface CreateReturn {
  id?: string | null;
  saleId: string;
  cnNo?: string | null;
  refundMethod: string;
  reason: string;
  items: ReturnLine[];
}

/**
 * What `ReturnsService.create` takes. `date` is set ONLY by the `/sync/push` replay; no
 * body parser reads it, so an online credit note is dated by the server's `now()`
 * (08 §10, #411).
 */
export type ReturnWrite = CreateReturn & { date?: Date | string | null };

/** The most one credit note may carry — the same bound `POST /sales` puts on a bill. */
const MAX_LINES = 200;

/**
 * The three refund methods the Returns screen offers (`returns_screen.dart:902`):
 * cash, transfer, and — only when the bill named a mechanic — deduct from his tab.
 *
 * Note these are NOT the sale's payment methods: a sale's transfer option is
 * `'โอน/QR'`, a refund's is plain `'โอน'`. They are copied from the screen rather
 * than harmonised, because CLAUDE.md makes the Thai strings behaviour parity.
 *
 * The whitelist is what stops a typo on `'หักจากเครดิต'` — a trailing space, one
 * dropped character — from silently becoming a refund that never reduces the
 * mechanic's balance, which is the same trap `parseCreateSale` guards for
 * `'เครดิตช่าง'`.
 */
const REFUND_METHODS = ['เงินสด', 'โอน', 'หักจากเครดิต'] as const;

/**
 * Validates the body by hand, like `sales.dto.ts` — Nest's `ValidationPipe` wants
 * `class-validator`, which this server does not depend on.
 *
 * Two things are deliberately not read even when present: `shiftId` (stamped from
 * the device's own open drawer) and anything naming a tenant or a device (ADR-0004);
 * nor `date` (see `ReturnWrite`).
 * `cnNo` is optional (Phase 2): when present, the server validates it against the
 * caller's device token and records the high-water mark; when omitted, the server
 * falls back to issuing one (C16). `id` is optional: the API client mints one per
 * credit note, and an id that already exists is replayed or refused by
 * `ReturnsService.existingReturn`; without one the server mints it.
 */
export function parseCreateReturn(body: unknown): CreateReturn {
  const b = asObject(withoutNul(body), 'body');
  const items = Array.isArray(b.items) ? b.items : [];
  if (items.length === 0)
    throw new BadRequestException('items must not be empty');
  if (items.length > MAX_LINES) {
    throw new BadRequestException(`items must hold at most ${MAX_LINES} lines`);
  }

  return {
    id: optionalUuid(b.id, 'id'),
    saleId: requiredUuid(b.saleId, 'saleId'),
    cnNo: optionalString(b.cnNo, 'cnNo'),
    refundMethod: requiredRefundMethod(b.refundMethod),
    // `returns.reason` is NOT NULL DEFAULT '' and the old app stores '' when staff
    // typed nothing (`input.reason ?? ''`).
    reason: b.reason === undefined || b.reason === null ? '' : String(b.reason),
    items: items.map((raw, i) => parseLine(raw, i)),
  };
}

function parseLine(raw: unknown, index: number): ReturnLine {
  const l = asObject(raw, `items[${index}]`);
  const qty = l.qty;
  if (
    typeof qty !== 'number' ||
    !Number.isInteger(qty) ||
    qty <= 0 ||
    qty > 1_000_000
  ) {
    throw new BadRequestException(
      `items[${index}].qty must be a positive integer`,
    );
  }
  // `toSatang` accepts negatives by design (a sale's `mechanicDelta` may be one), and
  // nothing downstream would catch this: the refund total is computed FROM the lines,
  // so a line priced at -1000 nets a smaller refund while still putting that line's
  // stock back on the shelf. The same bug was found and fixed in `sales.dto.ts`.
  const priceSatang = toSatang(l.price, `items[${index}].price`);
  if (priceSatang < 0) {
    throw new BadRequestException(`items[${index}].price must not be negative`);
  }
  const productId = requiredUuid(l.productId, `items[${index}].productId`);
  const name =
    typeof l.name === 'string' && l.name.trim() !== ''
      ? l.name.trim()
      : productId;
  return {
    productId,
    name,
    qty,
    priceSatang,
    originalQty: optionalCount(l.originalQty, `items[${index}].originalQty`),
  };
}

function asObject(value: unknown, field: string): Record<string, unknown> {
  if (typeof value !== 'object' || value === null || Array.isArray(value)) {
    throw new BadRequestException(`${field} must be an object`);
  }
  return value as Record<string, unknown>;
}

function requiredString(value: unknown, field: string): string {
  if (typeof value !== 'string' || value.trim() === '') {
    throw new BadRequestException(`${field} is required`);
  }
  return value;
}

function requiredRefundMethod(value: unknown): string {
  const method = requiredString(value, 'refundMethod');
  if (!(REFUND_METHODS as readonly string[]).includes(method)) {
    throw new BadRequestException(
      `refundMethod must be one of ${REFUND_METHODS.join(', ')}, got ${JSON.stringify(value)}`,
    );
  }
  return method;
}

function optionalCount(value: unknown, field: string): number | null {
  if (value === undefined || value === null) return null;
  if (typeof value !== 'number' || !Number.isInteger(value) || value < 0) {
    throw new BadRequestException(`${field} must be a non-negative integer`);
  }
  return value;
}

function optionalString(value: unknown, field: string): string | null {
  if (value === undefined || value === null || value === '') return null;
  if (typeof value !== 'string')
    throw new BadRequestException(`${field} must be a string`);
  return value;
}
