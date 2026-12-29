/**
 * #239 — pre-flight checks `tenant-import.service.ts` runs on the JSON alone, before any
 * write: `01_DATABASE.md §9` step 2 says stop and decide, never import and hope.
 *
 * Three gaps `#185`'s real-file run found, all the same shape (read `#22`'s lesson): a
 * value the importer would otherwise clamp or default away silently, corrupting the ledger
 * or moving a bill into the wrong day without raising anything. Refusing here, with the
 * offending ids, turns that into a 400 an operator can act on instead of a 500 mid-transaction
 * or a quiet wrong number.
 *
 * Pure: reads only the snapshot, exactly like `snapshot-tombstones.ts` (which this module's
 * caller runs alongside it). No DB access, so every rule here is unit-testable on its own.
 */

import { isUuid } from '../common/ids.js';
import {
  decodeQrImage,
  isBankCode,
  isPaymentAccountKind,
  isPromptPayId,
  MAX_ACTIVE_PAYMENT_ACCOUNTS,
  normaliseNickname,
} from '../payment-accounts/payment-accounts.rules.js';

type Row = Record<string, unknown>;

const rows = (v: unknown): Row[] =>
  Array.isArray(v) ? (v as unknown[]).filter((x): x is Row => !!x && typeof x === 'object') : [];

// ── 1. Duplicate document numbers ───────────────────────────────────────────────────────
// `receipt_no` / `cn_no` / `po_no` / `quote_no` (and credit payments' own `receipt_no`, a
// different table) are each `UNIQUE (tenant_id, …)` in Postgres (`01_DATABASE.md §5`). The
// generated fallback (`RC-<id>`, …) can never collide across distinct ids, so this only
// fires on an explicit number the file repeats — exactly what the unique index would raise
// as an unnamed 23505 mid-transaction.

export interface DuplicateDocNumber {
  table: string;
  field: string;
  value: string;
  ids: string[];
}

export function planDuplicateDocNumbers(snapshot: Row): DuplicateDocNumber[] {
  const out: DuplicateDocNumber[] = [];
  const scan = (table: string, field: string, xs: Row[], derive: (r: Row, id: string) => string) => {
    const byNumber = new Map<string, Set<string>>();
    for (const r of xs) {
      const id = String(r.id);
      const n = derive(r, id);
      const set = byNumber.get(n) ?? new Set<string>();
      set.add(id);
      byNumber.set(n, set);
    }
    for (const [value, ids] of byNumber) {
      if (ids.size > 1) out.push({ table, field, value, ids: [...ids] });
    }
  };
  scan('sales', 'receiptNo', rows(snapshot.sa_sales), (r, id) => String(r.receiptNo || r.receipt_no || `RC-${id}`));
  scan('returns', 'cnNo', rows(snapshot.sa_returns), (r, id) => String(r.cnNo || r.cn_no || `CN-${id}`));
  scan('purchaseOrders', 'poNo', rows(snapshot.sa_pos), (r, id) => String(r.poNo || r.po_no || `PO-${id}`));
  scan('quotes', 'quoteNo', rows(snapshot.sa_quotes), (r, id) => String(r.quoteNo || r.quote_no || `QT-${id}`));
  scan('creditPayments', 'receiptNo', rows(snapshot.sa_credit_payments), (r, id) => String(r.receiptNo || r.receipt_no || `CP-${id}`));
  return out;
}

// ── 2. Unparseable dates ────────────────────────────────────────────────────────────────
// `parseDate()` in `tenant-import.service.ts` falls back to `new Date()` when a value fails
// to parse, which moves a bill into *import time*. Absent (`null`/`undefined`) is a normal
// default (a field the export omits) and is never flagged — only a value the file actually
// supplies that `new Date(String(v))` cannot read.

export interface BadDate {
  table: string;
  id: string;
  field: string;
  value: unknown;
}

function isBadDate(v: unknown): boolean {
  if (v == null) return false;
  return isNaN(new Date(String(v)).getTime());
}

export function planUnparseableDates(snapshot: Row): BadDate[] {
  const out: BadDate[] = [];
  const check = (table: string, id: string, field: string, v: unknown) => {
    if (isBadDate(v)) out.push({ table, id, field, value: v });
  };

  for (const c of rows(snapshot.sa_customers)) {
    const id = String(c.id);
    check('customers', id, 'createdAt', c.createdAt ?? c.created_at);
    check('customers', id, 'deletedAt', c.deletedAt ?? c.deleted_at);
  }
  for (const m of rows(snapshot.sa_mechanics)) {
    const id = String(m.id);
    check('mechanics', id, 'createdAt', m.createdAt ?? m.created_at);
    check('mechanics', id, 'deletedAt', m.deletedAt ?? m.deleted_at);
  }
  for (const p of rows(snapshot.sa_products)) {
    // Only the server's own export has it: the client schema has no such column (#55).
    check('products', String(p.id), 'deletedAt', p.deletedAt ?? p.deleted_at);
  }
  for (const s of rows(snapshot.sa_sales)) {
    const id = String(s.id);
    check('sales', id, 'date', s.date);
    check('sales', id, 'voidedAt', s.voidedAt ?? s.voided_at);
  }
  for (const r of rows(snapshot.sa_returns)) check('returns', String(r.id), 'date', r.date);
  for (const po of rows(snapshot.sa_pos)) {
    const id = String(po.id);
    check('purchaseOrders', id, 'createdAt', po.createdAt ?? po.created_at);
    check('purchaseOrders', id, 'receivedAt', po.receivedAt ?? po.received_at);
    check('purchaseOrders', id, 'cancelledAt', po.cancelledAt ?? po.cancelled_at);
  }
  for (const q of rows(snapshot.sa_quotes)) {
    const id = String(q.id);
    check('quotes', id, 'date', q.date);
    check('quotes', id, 'validUntil', q.validUntil ?? q.valid_until);
    check('quotes', id, 'convertedAt', q.convertedAt ?? q.converted_at);
  }
  for (const m of rows(snapshot.sa_movements)) check('movements', String(m.id), 'date', m.date);
  for (const a of rows(snapshot.sa_payment_accounts)) {
    const id = String(a.id);
    check('paymentAccounts', id, 'createdAt', a.createdAt ?? a.created_at);
    check('paymentAccounts', id, 'updatedAt', a.updatedAt ?? a.updated_at);
    check('paymentAccounts', id, 'deletedAt', a.deletedAt ?? a.deleted_at);
  }
  for (const cp of rows(snapshot.sa_credit_payments)) check('creditPayments', String(cp.id), 'date', cp.date);

  const shifts: Array<{ sh: Row; idx: number }> = [
    ...(snapshot.sa_cash_drawer && typeof snapshot.sa_cash_drawer === 'object' ? [{ sh: snapshot.sa_cash_drawer as Row, idx: 0 }] : []),
    ...rows(snapshot.sa_shift_history).map((sh, i) => ({ sh, idx: i + 1 })),
  ];
  for (const { sh, idx } of shifts) {
    // A shift in the file carries no `id` (`01_DATABASE.md §9`'s trap) — labelled by date,
    // falling back to its position, so a violation is still findable in the file.
    const label = String(sh.id ?? sh.date ?? sh.dateStr ?? sh.date_str ?? `#${idx}`);
    check('shifts', label, 'openedAt', sh.openedAt ?? sh.opened_at);
    check('shifts', label, 'closedAt', sh.closedAt ?? sh.closed_at);
    check('shifts', label, 'archivedAt', sh.archivedAt ?? sh.archived_at);
    for (const [j, entry] of rows(sh.entries).entries()) {
      check('drawerEntries', `${label}:${String(entry.id ?? j)}`, 'createdAt', entry.createdAt ?? entry.created_at);
    }
  }
  rows(snapshot.sa_parked).forEach((ps, i) => check('parkedSales', String(ps.id ?? `#${i}`), 'parkedAt', ps.parkedAt ?? ps.parked_at));

  return out;
}

// ── 3. Validate-then-clamp ──────────────────────────────────────────────────────────────
// `#22`'s lesson, restated for import: `tenant-import.service.ts` used to write
// `Math.max(0, …)` / `Math.max(1, …)` straight over unvalidated input — a negative balance,
// a negative point total, a negative `minStock`, or a sale/return/PO/quote line's `qty` of
// zero, negative, non-integer, or missing all silently became 0 or 1. That changes stock
// arithmetic and the mechanic/customer ledgers with no error at all. A clamp on unvalidated
// input converts a loud corruption into a quiet one — refuse here instead; the importer's own
// clamps now run only on values this function has already accepted.
//
// `products.stock` is not here: it already has its own pre-flight refusal in
// `tenant-import.service.ts` (kept as-is, first found by #185 before this module existed).

export interface ClampViolation {
  table: string;
  id: string;
  field: string;
  value: unknown;
  rule: string;
}

function asNumber(v: unknown): number {
  return typeof v === 'number' ? v : parseFloat(String(v));
}

/**
 * Only ever reached on a value pre-flight (`planClampViolations`'s `finite`/`nonNegMoney`/
 * `positiveMoney` checks) has already accepted — `null`/`undefined` still default to 0 (the
 * same "absent" semantics pre-flight itself uses), but a *present* value that does not parse
 * now throws instead of silently becoming 0 (#239 review). This is defence in depth: getting
 * here on bad data means pre-flight's money coverage missed a field, and #22's lesson is that
 * a clamp on unvalidated input is exactly how that kind of gap stays invisible.
 */
export function round2(v: unknown): number {
  if (v == null) return 0;
  const num = typeof v === 'number' ? v : parseFloat(String(v));
  if (isNaN(num)) {
    throw new Error(`round2: unparseable money value ${JSON.stringify(v)} reached the write path — pre-flight should have refused it`);
  }
  return Math.round(num * 100) / 100;
}

interface DocMoney {
  subtotal: number;
  discount: number;
  total: number;
}

/**
 * The three figures the importer stores for a bill or a credit note. An absent subtotal or
 * discount is what the other figures leave for it; an absent total stays 0, because what was
 * paid is not ours to make up.
 */
function docMoney(subtotal: unknown, discount: unknown, total: unknown): DocMoney {
  const paid = round2(total);
  if (subtotal == null) return { subtotal: round2(paid + round2(discount)), discount: round2(discount), total: paid };
  const goods = round2(subtotal);
  if (discount == null && total != null) return { subtotal: goods, discount: Math.max(0, round2(goods - paid)), total: paid };
  return { subtotal: goods, discount: round2(discount), total: paid };
}

export const saleMoney = (s: Row): DocMoney => docMoney(s.subtotal, s.discount, s.total);
export const returnMoney = (r: Row): DocMoney =>
  docMoney(r.refundSubtotal ?? r.refund_subtotal, r.refundDiscount ?? r.refund_discount, r.refundTotal ?? r.refund_total);

/** The 0.02 baht of `ck_sales_money` / `ck_returns_money`, in whole satang as Postgres counts it. */
const addsUp = (expected: number, total: number): boolean => Math.abs(Math.round((expected - total) * 100)) <= 2;

export function planClampViolations(snapshot: Row): ClampViolation[] {
  const out: ClampViolation[] = [];

  const nonNegative = (table: string, id: string, field: string, v: unknown) => {
    if (v == null) return; // absent → the importer's own default (0), not a clamp on a real value
    const n = asNumber(v);
    if (!Number.isFinite(n) || n < 0) out.push({ table, id, field, value: v, rule: 'must be ≥ 0' });
  };
  const positiveInteger = (table: string, id: string, field: string, v: unknown) => {
    const n = asNumber(v);
    if (!Number.isFinite(n) || !Number.isInteger(n) || n < 1) {
      out.push({ table, id, field, value: v ?? null, rule: 'must be a positive whole number' });
    }
  };
  // #239 review (money fields `round2()` turns NaN into 0 for, with no pre-flight check at
  // all): `finite` covers every one of them — a value the file supplies that is not a number
  // silently became 0 with no error, corrupting a price, a total or a balance. `nonNegMoney`/
  // `positiveMoney` add the stricter rule where Postgres has a real `CHECK` on the column
  // (`1788652800000-InitialSchema.ts`): `products.price/cost >= 0`, `po_items.cost >= 0`,
  // `credit_payments.amount > 0`, `drawer_entries.amount > 0`; since `BooksStayRight` also the
  // sale and return line prices, and a bill's own three figures. Everywhere else (supplier
  // costs, `mechanicDelta`, mechanic running totals, shift cash) has no
  // `CHECK`, so only non-finite is refused — `mechanicDelta` in particular is negative by
  // design (a discount given), and refusing that would reject ordinary bills.
  const finite = (table: string, id: string, field: string, v: unknown) => {
    if (v == null) return;
    if (!Number.isFinite(asNumber(v))) out.push({ table, id, field, value: v, rule: 'must be a finite number' });
  };
  const nonNegMoney = (table: string, id: string, field: string, v: unknown) => {
    if (v == null) return;
    const n = asNumber(v);
    if (!Number.isFinite(n)) out.push({ table, id, field, value: v, rule: 'must be a finite number' });
    else if (round2(n) < 0) out.push({ table, id, field, value: v, rule: 'must be ≥ 0' });
  };
  const positiveMoney = (table: string, id: string, field: string, v: unknown) => {
    if (v == null) return;
    const n = asNumber(v);
    if (!Number.isFinite(n)) out.push({ table, id, field, value: v, rule: 'must be a finite number' });
    else if (n <= 0) out.push({ table, id, field, value: v, rule: 'must be > 0' });
  };

  for (const p of rows(snapshot.sa_products)) {
    const id = String(p.id);
    nonNegative('products', id, 'minStock', p.minStock ?? p.min_stock);
    nonNegMoney('products', id, 'price', p.price);
    nonNegMoney('products', id, 'cost', p.cost);
  }
  for (const sup of rows(snapshot.sa_suppliers)) {
    const id = String(sup.id);
    finite('suppliers', id, 'unitCost', sup.unitCost ?? sup.unit_cost);
    finite('suppliers', id, 'freight', sup.freight);
  }
  for (const c of rows(snapshot.sa_customers)) {
    const id = String(c.id);
    nonNegative('customers', id, 'points', c.points);
    finite('customers', id, 'totalSpend', c.totalSpend ?? c.total_spend);
  }
  for (const m of rows(snapshot.sa_mechanics)) {
    const id = String(m.id);
    nonNegative('mechanics', id, 'creditBalance', m.creditBalance ?? m.credit_balance);
    finite('mechanics', id, 'creditLimit', m.creditLimit ?? m.credit_limit);
    finite('mechanics', id, 'totalSales', m.totalSales ?? m.total_sales);
    finite('mechanics', id, 'totalCredit', m.totalCredit ?? m.total_credit);
    finite('mechanics', id, 'totalDiscount', m.totalDiscount ?? m.total_discount);
    finite('mechanics', id, 'totalMarkup', m.totalMarkup ?? m.total_markup);
  }

  for (const s of rows(snapshot.sa_sales)) {
    const id = String(s.id);
    nonNegative('sales', id, 'pointsGranted', s.pointsGranted ?? s.points_granted);
    const unread = out.length;
    nonNegMoney('sales', id, 'subtotal', s.subtotal);
    nonNegMoney('sales', id, 'discount', s.discount);
    nonNegMoney('sales', id, 'total', s.total);
    if (out.length === unread) {
      const { subtotal, discount, total } = saleMoney(s);
      if (!addsUp(Math.max(0, subtotal - discount), total)) {
        out.push({ table: 'sales', id, field: 'total', value: s.total ?? null, rule: `must be subtotal ${subtotal} less discount ${discount}` });
      }
    }
    // Negative by design: a mechanic markup/discount delta, never `CHECK`-constrained.
    finite('sales', id, 'mechanicDelta', s.mechanicDelta ?? s.mechanic_delta);
    rows(s.items).forEach((item, i) => {
      const lineId = `${id}:${i + 1}`;
      positiveInteger('saleItems', lineId, 'qty', item.qty);
      nonNegMoney('saleItems', lineId, 'price', item.price);
      finite('saleItems', lineId, 'costAtSale', item.costAtSale ?? item.cost);
    });
  }
  for (const r of rows(snapshot.sa_returns)) {
    const id = String(r.id);
    const unread = out.length;
    finite('returns', id, 'refundSubtotal', r.refundSubtotal ?? r.refund_subtotal);
    finite('returns', id, 'refundDiscount', r.refundDiscount ?? r.refund_discount);
    finite('returns', id, 'refundTotal', r.refundTotal ?? r.refund_total);
    if (out.length === unread) {
      const { subtotal, discount, total } = returnMoney(r);
      // May be below 0: the old app wrote that for a bill with more discount than goods.
      if (!addsUp(subtotal - discount, total)) {
        out.push({
          table: 'returns', id, field: 'refundTotal', value: r.refundTotal ?? r.refund_total ?? null,
          rule: `must be subtotal ${subtotal} less discount ${discount}`,
        });
      }
    }
    rows(r.items).forEach((item, i) => {
      const lineId = `${id}:${i + 1}`;
      positiveInteger('returnItems', lineId, 'qty', item.qty);
      nonNegMoney('returnItems', lineId, 'price', item.price);
      finite('returnItems', lineId, 'costAtSale', item.costAtSale ?? item.cost);
    });
  }
  for (const po of rows(snapshot.sa_pos)) {
    const id = String(po.id);
    rows(po.items).forEach((item, i) => {
      const lineId = `${id}:${i + 1}`;
      positiveInteger('poItems', lineId, 'qty', item.qty);
      nonNegMoney('poItems', lineId, 'cost', item.cost);
    });
  }
  for (const q of rows(snapshot.sa_quotes)) {
    const id = String(q.id);
    finite('quotes', id, 'subtotal', q.subtotal);
    finite('quotes', id, 'discount', q.discount);
    finite('quotes', id, 'total', q.total);
    rows(q.items).forEach((item, i) => {
      const lineId = `${id}:${i + 1}`;
      positiveInteger('quoteItems', lineId, 'qty', item.qty);
      finite('quoteItems', lineId, 'price', item.price);
    });
  }
  for (const cp of rows(snapshot.sa_credit_payments)) {
    positiveMoney('creditPayments', String(cp.id), 'amount', cp.amount);
  }

  const shiftsForMoney: Array<{ sh: Row; idx: number }> = [
    ...(snapshot.sa_cash_drawer && typeof snapshot.sa_cash_drawer === 'object' ? [{ sh: snapshot.sa_cash_drawer as Row, idx: 0 }] : []),
    ...rows(snapshot.sa_shift_history).map((sh, i) => ({ sh, idx: i + 1 })),
  ];
  for (const { sh, idx } of shiftsForMoney) {
    const label = String(sh.id ?? sh.date ?? sh.dateStr ?? sh.date_str ?? `#${idx}`);
    finite('shifts', label, 'startingCash', sh.startingCash ?? sh.starting_cash);
    finite('shifts', label, 'physicalCash', sh.physicalCash ?? sh.physical_cash);
    rows(sh.entries).forEach((entry, j) => {
      positiveMoney('drawerEntries', `${label}:${String(entry.id ?? j)}`, 'amount', entry.amount);
    });
  }

  if (snapshot.sa_settings && typeof snapshot.sa_settings === 'object') {
    const set = snapshot.sa_settings as Row;
    const qvd = set.quoteValidDays ?? set.quote_valid_days;
    if (qvd != null) {
      const n = asNumber(qvd);
      if (!Number.isFinite(n) || !Number.isInteger(n) || n < 1) {
        out.push({ table: 'settings', id: '-', field: 'quoteValidDays', value: qvd, rule: 'must be a positive whole number' });
      }
    }
    finite('settings', '-', 'taxRate', set.taxRate ?? set.tax_rate);
  }

  return out;
}

/** One line per violation, for a `BadRequestException` message the operator can act on. */
export function describeDuplicate(d: DuplicateDocNumber): string {
  return `${d.table}.${d.field} '${d.value}' is used by ${d.ids.map((id) => `'${id}'`).join(', ')}`;
}
export function describeBadDate(d: BadDate): string {
  return `${d.table}:${d.id}.${d.field} is not a parseable date (${JSON.stringify(d.value)})`;
}
export function describeClamp(c: ClampViolation): string {
  return `${c.table}:${c.id}.${c.field} ${c.rule} (got ${JSON.stringify(c.value)})`;
}

// ── 4. Ids must be lowercase UUIDs (#616) ───────────────────────────────────────────────
// Ids are `uuid` columns now. Legacy import is dropped: a snapshot from the old app (ids like
// `p1`, `slq3x9a_1a2b3c4d_7`) must never reach the importer, which only reads the shape this
// server's own `/backup/export` writes. Every row's own `id` is required (the export always
// writes one, shifts/drawer entries/parked bills included); a reference is checked only when
// the file supplies a value (an absent/null reference is a normal optional field), except a
// sale/return line's productId, which is required.

export interface BadId {
  table: string;
  field: string;
  value: unknown;
}

export function planBadIds(snapshot: Row): BadId[] {
  const out: BadId[] = [];
  const own = (table: string, r: Row, path: string) => {
    if (!isUuid(r.id)) out.push({ table, field: `${path}id`, value: r.id });
  };
  const refs = (table: string, r: Row, path: string, fields: string[]) => {
    for (const f of fields) {
      const v = r[f] ?? r[f.replace(/[A-Z]/g, (c) => `_${c.toLowerCase()}`)];
      if (v != null && v !== '' && !isUuid(v)) out.push({ table, field: `${path}${f}`, value: v });
    }
  };
  // A sale/return line's product is NOT NULL (`sale_items`/`return_items.product_id`) and the
  // export always writes it, so an absent one is refused here — the importer would otherwise
  // insert `String(undefined)` and fail in the worker with 22P02. A quote line may have none
  // (free-text line: `quote_items.product_id` is nullable and the export omits the key).
  const items = (table: string, r: Row, lineProduct: 'required' | 'optional') =>
    rows(r.items).forEach((it, i) => {
      const v = it.productId ?? it.product_id;
      if (lineProduct === 'required' && (v == null || v === '')) {
        out.push({ table, field: `items[${i}].productId`, value: v });
      } else {
        refs(table, it, `items[${i}].`, ['productId']);
      }
    });

  // [snapshot key, table label, reference fields, line items' productId]
  const specs: Array<[string, string, string[], 'required' | 'optional' | null]> = [
    ['sa_products', 'products', [], null],
    ['sa_customers', 'customers', [], null],
    ['sa_mechanics', 'mechanics', [], null],
    ['sa_sales', 'sales', ['customerId', 'mechanicId', 'shiftId', 'userId', 'deviceId', 'paymentAccountId'], 'required'],
    ['sa_returns', 'returns', ['saleId', 'customerId', 'mechanicId', 'shiftId', 'deviceId'], 'required'],
    ['sa_pos', 'purchaseOrders', [], 'optional'],
    ['sa_quotes', 'quotes', ['convertedSaleId'], 'optional'],
    ['sa_movements', 'movements', ['productId', 'refId'], null],
    ['sa_suppliers', 'suppliers', ['productId'], null],
    ['sa_credit_payments', 'creditPayments', ['mechanicId', 'shiftId', 'deviceId'], null],
    ['sa_payment_accounts', 'paymentAccounts', [], null],
  ];
  for (const [key, table, fields, lineProduct] of specs) {
    for (const r of rows(snapshot[key])) {
      own(table, r, '');
      refs(table, r, '', fields);
      if (lineProduct) items(table, r, lineProduct);
    }
  }

  const shifts: Row[] = [
    ...(snapshot.sa_cash_drawer && typeof snapshot.sa_cash_drawer === 'object' ? [snapshot.sa_cash_drawer as Row] : []),
    ...rows(snapshot.sa_shift_history),
  ];
  for (const sh of shifts) {
    own('shifts', sh, '');
    refs('shifts', sh, '', ['deviceId', 'openedBy']);
    rows(sh.entries).forEach((e, j) => {
      own('drawerEntries', e, `entries[${j}].`);
      refs('drawerEntries', e, `entries[${j}].`, ['createdBy']);
    });
  }
  for (const ps of rows(snapshot.sa_parked)) own('parkedSales', ps, '');
  return out;
}

export function describeBadId(b: BadId): string {
  return `${b.table}.${b.field} = ${JSON.stringify(b.value)}`;
}

// ── 5. QR payment accounts (contract §1/§2) ─────────────────────────────────────────────
// Every row is judged by the same rules the API applies (`payment-accounts.rules.ts`), so a
// file can never write an account `POST /payment-accounts` would have refused — nor one the
// table's CHECKs or `uq_payment_accounts_default` would refuse mid-transaction as a 500. The
// shop-wide rules are checked over the active (not `deletedAt`) rows: at most one default,
// at most five.

export interface PaymentAccountViolation {
  id: string;
  problem: string;
}

export function planPaymentAccountViolations(snapshot: Row): PaymentAccountViolation[] {
  const out: PaymentAccountViolation[] = [];
  const accounts = rows(snapshot.sa_payment_accounts);
  const seen = new Set<string>();
  let activeCount = 0;
  const activeDefaults: string[] = [];
  for (const a of accounts) {
    const id = String(a.id);
    const bad = (problem: string) => out.push({ id, problem });
    if (seen.has(id)) bad('id appears more than once');
    seen.add(id);
    if (normaliseNickname(a.nickname) === null) bad('nickname must be 1–40 characters');
    if (!isBankCode(a.bankCode ?? a.bank_code)) bad(`unknown bankCode ${JSON.stringify(a.bankCode ?? a.bank_code)}`);
    const kind = a.kind;
    const promptpayId = a.promptpayId ?? a.promptpay_id;
    const image = a.imageBase64 ?? a.image_base64;
    const mime = a.imageMime ?? a.image_mime;
    if (!isPaymentAccountKind(kind)) {
      bad(`kind must be 'promptpay' or 'image', got ${JSON.stringify(kind)}`);
    } else if (kind === 'promptpay') {
      if (!isPromptPayId(promptpayId)) bad('promptpayId must be 10 digits starting with 0, 13 digits or 15 digits');
      if (image != null || mime != null) bad("a 'promptpay' account must carry no image");
    } else {
      if (promptpayId != null) bad("an 'image' account must carry no promptpayId");
      const decoded = decodeQrImage(image, mime);
      if ('problem' in decoded) bad(decoded.problem);
    }
    const isDefault = a.isDefault ?? a.is_default;
    if (isDefault != null && typeof isDefault !== 'boolean') bad('isDefault must be a boolean');
    const sortOrder = a.sortOrder ?? a.sort_order;
    if (sortOrder != null && (typeof sortOrder !== 'number' || !Number.isInteger(sortOrder) || sortOrder < 0 || sortOrder > 10_000)) {
      bad('sortOrder must be a whole number from 0 to 10000');
    }
    if ((a.deletedAt ?? a.deleted_at) == null) {
      activeCount++;
      if (isDefault === true) activeDefaults.push(id);
    }
  }
  if (activeDefaults.length > 1) {
    out.push({ id: activeDefaults.join(', '), problem: 'more than one active account is the default' });
  }
  if (activeCount > MAX_ACTIVE_PAYMENT_ACCOUNTS) {
    out.push({ id: '-', problem: `${activeCount} active accounts, at most ${MAX_ACTIVE_PAYMENT_ACCOUNTS} allowed` });
  }
  return out;
}

export function describePaymentAccountViolation(v: PaymentAccountViolation): string {
  return `paymentAccounts:${v.id} ${v.problem}`;
}
