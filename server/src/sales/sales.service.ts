import { HttpException, HttpStatus, Injectable, Optional } from '@nestjs/common';
import { InjectQueue } from '@nestjs/bullmq';
import { Queue } from 'bullmq';
import type { EntityManager } from 'typeorm';
import { AuditService } from '../audit/audit.service.js';
import { newUuid } from '../common/ids.js';
import { fromSatang, pointsFor, satangOf } from '../common/money.js';
import { currentRequestContext, onTransactionCommit } from '../common/request-context.js';
import { MetricsService } from '../metrics/metrics.service.js';
import { TenantService } from '../common/database/tenant.service.js';
import { returning } from '../common/sql.js';
import { DocNumberService } from '../documents/doc-number.service.js';
import { TenantCache } from '../infra/tenant-cache.service.js';
import { ShiftsService } from '../shifts/shifts.service.js';
import { ReviewItemsService } from '../review-items/review-items.service.js';
import { enqueueAfterCommit } from '../queue/enqueue-after-commit.js';
import { JOB_SALE_CREATED, QUEUE_SALE_POST } from '../queue/queue.constants.js';
import type { CreateSale, GoodsLine, SaleLine, SaleWrite } from './sales.dto.js';
import { QR_PAYMENT_METHOD } from '../payment-accounts/payment-accounts.rules.js';

/** Who is ringing the bill up — read from the token, never from the body. */
export interface SaleActor {
  userId: string;
  deviceId: string;
}

/** What `POST /sales` answers with (02_API_SCREENS.md §3.1). */
export interface CreateSaleResult {
  id: string;
  receiptNo: string;
  total: string;
  pointsGranted: number;
  date: string;
  /**
   * The drawer this bill was rung up on, stamped server-side from the device's own
   * open shift (#28). Always set on a new bill — no open shift is `409 NO_OPEN_SHIFT`
   * — but nullable because a replayed or imported bill may predate that rule. The client cannot compute it — its
   * own idea of the open drawer is a cache — so it comes back here (#82).
   */
  shiftId: string | null;
  /**
   * The QR account the bill was paid into, as stored (contract §3): null for every
   * non-`โอน/QR` bill, and for a replayed offline bill whose account this shop does not have.
   */
  paymentAccountId: string | null;
  /** Every product this bill touched, so the client patches its cache without a re-read. */
  products: { id: string; stock: number }[];
  /**
   * The lines as stored, carrying the cost frozen at sale time (ADR-0008). Only the
   * server has it: `products.cost` is rewritten by every weighted-average PO receive,
   * so a client reading it later reads a cost this bill never went out at.
   */
  items: SaleLineOut[];
  /** The ledger rows this bill wrote, so the stock log is not blind to sales (#82). */
  movements: MovementOut[];
  /**
   * The mechanic's balance once this bill is on it; null when the bill names none.
   * Kept alongside `mechanicAfter` — it is what every existing reader looks at.
   */
  mechanicCreditBalanceAfter: string | null;
  /** All four running totals `applyMechanic` moved; null when the bill names none. */
  mechanicAfter: MechanicAfter | null;
  /** The customer's row after the bill (ADR-0010 §3); null when the bill names none. */
  customerAfter: CustomerAfter | null;
}

export interface CustomerAfter {
  id: string;
  points: number;
  totalSpend: string;
}

/** One stored sale line, with the one field on it the client cannot recover later. */
export interface SaleLineOut {
  lineNo: number;
  productId: string;
  costAtSale: string;
}

/**
 * One `movements` row exactly as it was written. Money-free by construction — the
 * ledger records quantities, never amounts — so nothing here needs converting.
 *
 * 🔴 `type` is the row's own: a sale writes `'sale'`, a credit note `'return'` and a
 * void `'void'` (migration `1788652800003`). Never collapse the last two: reports
 * group by this column, and a void counted as a return is a refund that never happened.
 */
export interface MovementOut {
  id: string;
  productId: string;
  partNo: string;
  name: string;
  delta: number;
  type: string;
  note: string | null;
  stockAfter: number;
  date: string;
}

/**
 * The mechanic's four running totals after a write.
 *
 * 🔴 `total_credit` is deliberately absent. It is the JS app's legacy alias of
 * `total_discount` (decision #11); the server never writes it, so returning it would
 * invite the client to patch a column that has no authority behind it.
 */
export interface MechanicAfter {
  id: string;
  totalSales: string;
  totalDiscount: string;
  totalMarkup: string;
  creditBalance: string;
}

/** `movements` as the `RETURNING` clause hands it back. */
export interface MovementRow {
  id: string;
  product_id: string;
  part_no: string;
  name: string;
  delta: number;
  type: string;
  note: string | null;
  stock_after: number;
  date: Date;
}

/** `mechanics` as the ledger update and the replay read return it. */
export interface MechanicRow {
  id: string;
  total_sales: string;
  total_discount: string;
  total_markup: string;
  credit_balance: string;
}

/** What `lockMechanicAndCheckLimit` hands back when the bill went past the limit on the flag. */
interface CreditOverride {
  creditLimit: number;
  creditBalanceBefore: number;
}

/** A product row as the locking select returns it. */
interface LockedProduct {
  id: string;
  part_no: string;
  name: string;
  name_th: string;
  cost: string;
  stock: number;
  deleted: boolean;
}

/** A customer row as the ledger update and the replay read return it. */
interface CustomerRow {
  id: string;
  points: number;
  total_spend: string;
}

/** How much of one product the whole bill wants, and where it was first asked for. */
interface Demand {
  productId: string;
  qty: number;
  /** The name the client used, for the "not in stock" line — that product has no row. */
  requestedName: string;
  firstLineIndex: number;
}

/** The client's arithmetic may differ from ours by this much and still be believed. */
const TOTAL_TOLERANCE_SATANG = 1;

/** Postgres `unique_violation` — the bill's own primary key, under a race. */
const UNIQUE_VIOLATION = '23505';

/** Postgres `foreign_key_violation` — an unknown `customer_id` / `mechanic_id`. */
const FOREIGN_KEY_VIOLATION = '23503';

/** agent ร่าง — owner approval */
const SOLD_AFTER_DELETE_NOTE = 'ขายตอนออฟไลน์ หลังสินค้าถูกลบ';

/** The one payment method that goes on the mechanic's tab instead of into the drawer. */
export const MECHANIC_CREDIT = 'เครดิตช่าง';

/**
 * The sale transaction — the heart of the system.
 *
 * Everything below runs inside one transaction (the route's `runIdempotent` opens it with
 * `TenantService.runTx`, and this service's own `runTx` joins it), in the order #20 fixes:
 *
 *   1. the idempotency claim (`runIdempotent`, before this method is called)
 *      — then the client-`id` replay, then the device's open drawer `FOR SHARE`,
 *      `409 NO_OPEN_SHIFT` when there is none (owner's decision, 2026-09-13)
 *   2. lock the mechanic's row, if the bill names one, and for a credit sale check
 *      the limit — refused here, the bill holds no product lock
 *   3. `SELECT ... ORDER BY id FOR UPDATE` — the ordering is the deadlock guard
 *   4. build the *complete* Thai error from that locked read
 *   5. deduct, keeping `stock >= qty` in the predicate as an assertion
 *   6. issue the receipt number
 *   7. insert the header and the lines, `cost_at_sale` from the same locked read
 *   8. insert the `movements` rows
 *   9. the ledger: customer points and spend, the mechanic's tab and statistics
 *      (#21, rule for rule from `sales_repository.dart`), and the audit row when
 *      the bill went past the credit limit on `overrideCreditLimit`
 *  10. commit — and only then may anything external happen
 *
 * This closes a real race the Dart reference has: `sales_repository.dart` pre-checks
 * stock *outside* its transaction and then opens one to deduct. It has never bitten
 * because the shop has one machine.
 */
@Injectable()
export class SalesService {
  constructor(
    private readonly docNumbers: DocNumberService,
    private readonly shifts: ShiftsService,
    private readonly audit: AuditService,
    private readonly cache: TenantCache,
    private readonly tenants: TenantService,
    private readonly metrics: MetricsService,
    @Optional() @InjectQueue(QUEUE_SALE_POST) private readonly salePostQueue?: Queue,
  ) {}

  create(dto: SaleWrite, actor: SaleActor): Promise<CreateSaleResult> {
    return this.tenants.runTx(() => this.createIn(dto, actor));
  }

  private async createIn(
    dto: SaleWrite,
    actor: SaleActor,
  ): Promise<CreateSaleResult> {
    const { tenantId, manager } = currentRequestContext();

    // Arithmetic first: a 409 for a total that does not add up must not take
    // `FOR UPDATE` on every product on the bill and hold them until rollback.
    this.assertTotals(dto);

    // §3.1 makes the client's `id` a natural idempotency key. A retry that lost its
    // Idempotency-Key — a page reload, an app restart — must not be a 500 on the
    // primary key: the bill really was written, and an error here sends staff to ring
    // it up a second time.
    const existing = await this.existingSale(manager, tenantId, dto);
    if (existing) return existing;

    // No open drawer, no sale — any payment method (owner's decision, 2026-09-13): a
    // bill stamped with no shift is money no closing report counts. After the replay,
    // so a bill committed while the drawer was open is still answered once it has
    // closed; before every other lock, so a refusal holds no mechanic or product row.
    // Stamped from the device's own drawer, never from the body (#28), and taken
    // `FOR SHARE` so a close cannot count the drawer while this bill is still going
    // into it — see `requireOpenShiftIdFor` for why that cannot deadlock.
    const shiftId = await this.shifts.requireOpenShiftIdFor(
      manager,
      tenantId,
      actor.deviceId,
    );

    // A plain read, no lock: accounts are only ever soft-deleted, so the row cannot vanish
    // before the insert below, whose FK check takes `FOR KEY SHARE` on it — after the
    // product and counter locks, which keeps the documented lock order. Before them, so a
    // `400 PAYMENT_ACCOUNT_NOT_FOUND` holds no mechanic or product row.
    const paymentAccountId = await this.resolvePaymentAccount(manager, tenantId, dto);

    // Mechanic before products, always: a bill refused for the credit limit must not
    // be holding product locks while it rolls back, and the check and the balance
    // update below have to sit under one lock or two credit bills can both pass.
    // Every bill naming a mechanic takes this lock, not just credit ones — a cash
    // bill that locked products first and the mechanic later would deadlock against
    // a credit bill for the same mechanic sharing one product.
    const override = await this.lockMechanicAndCheckLimit(manager, tenantId, dto);

    const demands = aggregate(dto.items);
    const locked = await this.lockProducts(manager, tenantId, demands, dto.soldOffline === true);
    await this.coverDeleted(manager, tenantId, demands, locked);
    this.assertStock(demands, locked);

    const stockAfter = await this.deduct(manager, tenantId, demands, locked);

    const receiptNo = await this.docNumbers.resolveDocNumber(manager, {
      tenantId,
      deviceId: actor.deviceId,
      docType: 'receipt',
      clientDocNumber: dto.receiptNo,
    });

    const pointsGranted = pointsFor(dto.totalSatang);
    const date = await this.insertSale(
      manager,
      tenantId,
      dto,
      actor,
      receiptNo,
      pointsGranted,
      shiftId,
      paymentAccountId,
    );
    const items = await this.insertLines(manager, tenantId, dto, locked);
    const movements = await this.insertMovements(
      manager,
      tenantId,
      dto.id,
      demands,
      locked,
      stockAfter,
    );

    const customerAfter = await this.applyCustomer(
      manager,
      tenantId,
      dto,
      pointsGranted,
    );
    const mechanicAfter = await this.applyMechanic(manager, tenantId, dto);
    const mechanicCreditBalanceAfter = mechanicAfter?.creditBalance ?? null;
    if (override && mechanicCreditBalanceAfter !== null) {
      // §8.2: who let this bill past the limit, and by how much. On the request
      // transaction on purpose — an override recorded for a bill that rolled back
      // would be a lie.
      await this.audit.log(manager, {
        tenantId,
        userId: actor.userId,
        deviceId: actor.deviceId,
        action: 'sale.credit_limit_override',
        entity: 'mechanic',
        entityId: dto.mechanicId!,
        after: {
          saleId: dto.id,
          total: fromSatang(dto.totalSatang),
          creditLimit: fromSatang(override.creditLimit),
          creditBalanceBefore: fromSatang(override.creditBalanceBefore),
          creditBalanceAfter: mechanicCreditBalanceAfter,
        },
      });
      if (dto.soldOffline) {
        await ReviewItemsService.insertIn(manager, tenantId, {
          kind: 'credit_override',
          refId: dto.id,
          details: {
            saleId: dto.id,
            mechanicId: dto.mechanicId!,
            total: fromSatang(dto.totalSatang),
            creditLimit: fromSatang(override.creditLimit),
            creditBalanceAfter: mechanicCreditBalanceAfter,
          },
        });
      }
    }

    // #32: every line's stock moved, and the customer's spend/points and the mechanic's
    // totals/tab with it — stale once this commits. A refusal above (409) or a rollback
    // below never runs the hooks.
    this.cache.invalidateAfterCommit(tenantId, 'products');
    if (dto.customerId !== null) this.cache.invalidateAfterCommit(tenantId, 'customers');
    if (dto.mechanicId !== null) this.cache.invalidateAfterCommit(tenantId, 'mechanics');
    onTransactionCommit(() => this.metrics.recordDocument('sale'));

    if (this.salePostQueue) {
      const productIds = demands.map((d) => d.productId);
      const saleId = dto.id;
      enqueueAfterCommit(
        this.salePostQueue,
        JOB_SALE_CREATED,
        { tenantId, correlationId: saleId, saleId, receiptNo, productIds },
        `sale-created:${tenantId}:${saleId}`,
      );
    }

    return {
      id: dto.id,
      receiptNo,
      total: fromSatang(dto.totalSatang),
      pointsGranted,
      date,
      shiftId,
      paymentAccountId,
      // Deliberately no `offlineOk`: it has no storage in phase 1, and a field the
      // server invents is a field the client will eventually trust.
      products: demands.map((d) => ({
        id: d.productId,
        stock: stockAfter.get(d.productId)!,
      })),
      items,
      movements,
      mechanicCreditBalanceAfter,
      mechanicAfter,
      customerAfter,
    };
  }

  /**
   * The account to store on the bill (contract §3). A soft-deleted account of this shop is
   * accepted — the counter may have chosen it before the owner deleted it. Online, an id
   * this shop has no row for (unknown, or another shop's: RLS hides it) is
   * `400 PAYMENT_ACCOUNT_NOT_FOUND`; on a `/sync/push` replay (`soldOffline`) the bill was
   * already paid, so the id is dropped to null instead of refusing it.
   */
  private async resolvePaymentAccount(
    manager: EntityManager,
    tenantId: string,
    dto: SaleWrite,
  ): Promise<string | null> {
    // The parsers already guarantee this; kept so the CHECK can never be the one to refuse.
    if (dto.paymentAccountId === null || dto.paymentMethod !== QR_PAYMENT_METHOD) return null;
    const rows = (await manager.query(
      `SELECT 1 FROM payment_accounts WHERE tenant_id = $1::uuid AND id = $2`,
      [tenantId, dto.paymentAccountId],
    )) as unknown[];
    if (rows.length > 0) return dto.paymentAccountId;
    if (dto.soldOffline) return null;
    throw new HttpException(
      {
        code: 'PAYMENT_ACCOUNT_NOT_FOUND',
        message: 'ไม่พบบัญชีรับเงินที่เลือก กรุณาเลือกบัญชีใหม่',
      },
      HttpStatus.BAD_REQUEST,
    );
  }

  /**
   * Takes the mechanic's row lock for the rest of the transaction and, when the bill
   * is going on the tab, checks the limit — `newBalance > creditLimit`, exactly the
   * test in `checkout_screen.dart:561`, with no special case for a limit of 0.
   *
   * Over the limit without the flag is `409 CREDIT_LIMIT_EXCEEDED`; the client owns
   * the Thai confirm dialog and resends with `overrideCreditLimit: true`, which is
   * the case this returns non-null for, so the caller can write the audit row. A
   * flag on a bill that was never over the limit is nothing to record.
   *
   * No row is not an error here: `insertSale`'s foreign key already turns an
   * unknown mechanic into the 400 it deserves.
   */
  private async lockMechanicAndCheckLimit(
    manager: EntityManager,
    tenantId: string,
    dto: CreateSale,
  ): Promise<CreditOverride | null> {
    if (dto.mechanicId === null) return null;
    const rows = (await manager.query(
      `SELECT credit_limit, credit_balance FROM mechanics
        WHERE tenant_id = $1::uuid AND id = $2 FOR UPDATE`,
      [tenantId, dto.mechanicId],
    )) as { credit_limit: string; credit_balance: string }[];
    if (rows.length === 0 || dto.paymentMethod !== MECHANIC_CREDIT) return null;

    const creditLimit = satangOf(rows[0].credit_limit);
    const creditBalance = satangOf(rows[0].credit_balance);
    const newBalance = creditBalance + dto.totalSatang;
    if (newBalance <= creditLimit) return null;

    if (!dto.overrideCreditLimit) {
      throw new HttpException(
        {
          code: 'CREDIT_LIMIT_EXCEEDED',
          message:
            'Credit limit exceeded; resend with overrideCreditLimit to confirm.',
          details: {
            creditLimit: fromSatang(creditLimit),
            creditBalance: fromSatang(creditBalance),
            newBalance: fromSatang(newBalance),
          },
        },
        HttpStatus.CONFLICT,
      );
    }
    return { creditLimit, creditBalanceBefore: creditBalance };
  }

  /**
   * `points += pointsGranted`, `total_spend += total` — `sales_repository.dart`, which
   * does not filter on `deleted_at`, so neither does this. `GREATEST(0, …)` is #21's
   * rule for every running total — the `>= 0` CHECKs are assertions that the clamp is
   * present, never a user-facing path. (The Dart sale path has no clamp; only its
   * return path does, and a sale only ever adds.)
   */
  private async applyCustomer(
    manager: EntityManager,
    tenantId: string,
    dto: CreateSale,
    pointsGranted: number,
  ): Promise<CustomerAfter | null> {
    if (dto.customerId === null) return null;
    const rows = returning<CustomerRow>(
      await manager.query(
        `UPDATE customers
            SET points = GREATEST(0, points + $3),
                total_spend = GREATEST(0, total_spend + $4),
                updated_at = now()
          WHERE tenant_id = $1::uuid AND id = $2
      RETURNING id, points, total_spend`,
        [tenantId, dto.customerId, pointsGranted, fromSatang(dto.totalSatang)],
      ),
    );
    return rows.length === 0 ? null : customerAfter(rows[0]);
  }

  /**
   * The mechanic's statistics and tab, rule for rule from `sales_repository.dart`:
   * `total_sales += total`; a negative `mechanic_delta` is a discount given, a
   * positive one a markup; and the bill goes on `credit_balance` only when it was
   * paid with `'เครดิตช่าง'`.
   *
   * 🔴 `total_credit` is never written **and never returned**. It is the JS app's
   * legacy alias of `total_discount` (decision #11); `POST /returns` reads it only as
   * a fallback for the discount base, and a server that also wrote it would double
   * the figure.
   *
   * All four totals come back (#82), not just the balance: the mechanics screen shows
   * every one of them, and the client may not recompute a server-owned figure.
   */
  private async applyMechanic(
    manager: EntityManager,
    tenantId: string,
    dto: CreateSale,
  ): Promise<MechanicAfter | null> {
    if (dto.mechanicId === null) return null;
    const delta = dto.mechanicDeltaSatang ?? 0;
    const rows = returning<MechanicRow>(
      await manager.query(
        `UPDATE mechanics
            SET total_sales = GREATEST(0, total_sales + $3),
                total_discount = GREATEST(0, total_discount + $4),
                total_markup = GREATEST(0, total_markup + $5),
                credit_balance = GREATEST(0, credit_balance + $6),
                updated_at = now()
          WHERE tenant_id = $1::uuid AND id = $2
      RETURNING id, total_sales, total_discount, total_markup, credit_balance`,
        [
          tenantId,
          dto.mechanicId,
          fromSatang(dto.totalSatang),
          fromSatang(delta < 0 ? -delta : 0),
          fromSatang(delta > 0 ? delta : 0),
          fromSatang(
            dto.paymentMethod === MECHANIC_CREDIT ? dto.totalSatang : 0,
          ),
        ],
      ),
    );
    return rows.length === 0 ? null : mechanicAfter(rows[0]);
  }

  /**
   * Locks every product on the bill, in id order.
   *
   * **The ordering is the deadlock guard, not decoration:** two bills sharing two
   * products, each locking them in its own arrival order, deadlock; locking both in
   * the same order makes the second wait instead.
   *
   * A deleted part is not for sale. But a bill from the outbox was sold before the till could
   * know: the goods and the money have changed hands, so there it counts, and stays deleted.
   */
  private lockProducts(
    manager: EntityManager,
    tenantId: string,
    demands: Demand[],
    soldOffline: boolean,
  ): Promise<LockedProduct[]> {
    return manager.query(
      `SELECT id, part_no, name, name_th, cost, stock, deleted_at IS NOT NULL AS deleted
         FROM products
        WHERE tenant_id = $1::uuid AND id = ANY($2::uuid[]) ${soldOffline ? '' : 'AND deleted_at IS NULL'}
        ORDER BY id
          FOR UPDATE`,
      [tenantId, demands.map((d) => d.productId)],
    ) as Promise<LockedProduct[]>;
  }

  /**
   * Gives a deleted part the pieces an offline bill sold beyond its stock, as an adjustment on
   * record. A part on sale is refused instead, and the owner corrects its stock and sends the
   * bill again; a deleted one takes no correction, so its bill would be refused for ever.
   */
  private async coverDeleted(
    manager: EntityManager,
    tenantId: string,
    demands: Demand[],
    locked: LockedProduct[],
  ): Promise<void> {
    for (const p of locked) {
      const short = demands.find((d) => d.productId === p.id)!.qty - p.stock;
      if (!p.deleted || short <= 0) continue;
      p.stock += short;
      await manager.query(
        `UPDATE products SET stock = $3 WHERE tenant_id = $1::uuid AND id = $2`,
        [tenantId, p.id, p.stock],
      );
      await manager.query(
        `INSERT INTO movements (tenant_id, id, product_id, part_no, name, delta, type, note, stock_after)
              VALUES ($1::uuid, $2, $3, $4, $5, $6, 'adjustment-in', $7, $8)`,
        [tenantId, newUuid(), p.id, p.part_no, p.name, short, SOLD_AFTER_DELETE_NOTE, p.stock],
      );
    }
  }

  /**
   * Builds the **whole** Thai error from the locked read and throws once for the bill.
   *
   * `UPDATE ... WHERE stock >= qty` cannot do this: a row count of zero cannot tell
   * "not enough" from "no such product". Nor can failing fast on the first bad line —
   * staff would re-submit the bill once per missing item to discover what is short.
   * Strings are verbatim from `sales_repository.dart`, which ported them from `db.js`.
   */
  private assertStock(demands: Demand[], locked: LockedProduct[]): void {
    const byId = new Map(locked.map((p) => [p.id, p]));
    const lines: string[] = [];
    const details: {
      productId: string;
      stock: number | null;
      requested: number;
    }[] = [];

    for (const d of demands) {
      const p = byId.get(d.productId);
      if (!p) {
        lines.push(`${d.requestedName}: ไม่พบในสต็อก`);
        details.push({ productId: d.productId, stock: null, requested: d.qty });
      } else if (p.stock < d.qty) {
        lines.push(`${p.name}: สต็อก ${p.stock} แต่ต้องการ ${d.qty}`);
        details.push({
          productId: d.productId,
          stock: p.stock,
          requested: d.qty,
        });
      }
    }

    if (lines.length > 0) throw insufficientStock(lines, details);
  }

  /**
   * The client owns the money because the receipt is already printed; the server
   * checks its arithmetic (§1.3). More than one satang apart is `409 TOTAL_MISMATCH`;
   * within tolerance the client's own values are what get stored.
   *
   * The server never compares a line price against the catalogue price — a bill rung
   * up at a haggled price is an ordinary day at this counter, not an error.
   */
  private assertTotals(dto: CreateSale): void {
    assertSaleTotals(dto);
  }

  /**
   * Deducts, strictly. `stock >= qty` stays in the predicate as an assertion against
   * our own bugs — the rows are already locked, so it can only fail if something
   * above this line is wrong, and a silent clamp to zero would hide inventory loss.
   * (`adjustStock` is the one path that may clamp; a sale never is.)
   */
  private async deduct(
    manager: EntityManager,
    tenantId: string,
    demands: Demand[],
    locked: LockedProduct[],
  ): Promise<Map<string, number>> {
    const stockAfter = new Map<string, number>();
    // Order does not matter here: `lockProducts` already holds every one of these rows
    // for the rest of the transaction, so no other writer can interleave.
    for (const d of demands) {
      const rows = returning<{ stock: number }>(
        await manager.query(
          `UPDATE products
              SET stock = stock - $3, updated_at = now()
            WHERE tenant_id = $1::uuid AND id = $2 AND stock >= $3
        RETURNING stock`,
          [tenantId, d.productId, d.qty],
        ),
      );

      if (rows.length === 0) {
        const before = locked.find((p) => p.id === d.productId)?.stock;
        throw new Error(
          `Stock underflow on ${d.productId}: locked at ${before}, wanted ${d.qty}.`,
        );
      }
      stockAfter.set(d.productId, rows[0].stock);
    }
    return stockAfter;
  }

  /**
   * The bill already written under this `id`, replayed — or null if there is none.
   *
   * Read before anything is locked or deducted, so a duplicate costs one indexed
   * lookup and touches no stock. The stock reported back is the stock as it stands
   * now, which is what the client's cache should hold either way.
   *
   * A **voided** bill is the one id that is not replayed: see below.
   *
   * Public for `POST /sync/push`'s client-id replay of `sale.create` (#455): its
   * reply must be this route's reply, so it is built here, in one place. The push
   * passes `soldOffline: true`, which makes a voided bill replay instead of `409
   * SALE_VOIDED`, as the push's own replay did before #455.
   *
   * The push calls it BEFORE parsing the op (08 §8.3 step 2), with no `items`: an
   * already-stored bill must replay even when today's parser would refuse its body.
   * So only `id`/`totalSatang` and, when they read, the goods (`sentLines`) come from the
   * caller; the customer, the mechanic and the lines come from the stored rows. With `items` (the online routes) the reply
   * keeps the request's own line order; without, the stored `line_no` order.
   */
  async existingSale(
    manager: EntityManager,
    tenantId: string,
    dto: Pick<SaleWrite, 'id' | 'totalSatang' | 'soldOffline'> & {
      items?: SaleLine[];
      /** The push's lines, when they read (`replayProbeOf`): compared, not used for the reply. */
      sentLines?: GoodsLine[] | null;
    },
  ): Promise<CreateSaleResult | null> {
    const rows = (await manager.query(
      `SELECT receipt_no, total, points_granted, date, voided, shift_id, customer_id, mechanic_id,
              payment_account_id
         FROM sales WHERE tenant_id = $1::uuid AND id = $2`,
      [tenantId, dto.id],
    )) as {
      receipt_no: string;
      total: string;
      points_granted: number;
      date: Date;
      voided: boolean;
      shift_id: string | null;
      payment_account_id: string | null;
      customer_id: string | null;
      mechanic_id: string | null;
    }[];
    if (rows.length === 0) return null;

    if (satangOf(rows[0].total) !== dto.totalSatang) {
      // A different bill wearing an id that is already taken. A UUIDv7 makes this
      // essentially impossible, so it means a client bug — and silently answering with
      // the old bill would lose the new one's money.
      throw saleIdReused();
    }

    if (rows[0].voided && !dto.soldOffline) {
      // The bill under this id has been cancelled: its stock is back on the shelf and
      // its money is out of the closing report. Replaying it would answer 201 with a
      // receipt number, a total and points for a bill that no longer stands, and the
      // counter would read that as "the sale went through".
      //
      // The reason a duplicate is replayed rather than refused — a 409 reads at the
      // counter as "it didn't go through", so staff ring the bill up again and the
      // shop really does sell twice — points the other way once the bill is voided:
      // nothing was sold, so ringing it up again is not a second sale, it is the only
      // way to get a bill that stands. Refusing costs one re-ring; replaying lets the
      // goods leave the shop under a bill that was cancelled.
      throw new HttpException(
        { code: 'SALE_VOIDED', message: 'Bill already voided' },
        HttpStatus.CONFLICT,
      );
    }

    // The lines as stored (#82): `cost_at_sale` is the whole point, and only the row
    // has it — `products.cost` has moved on with every PO receive since.
    const lines = (await manager.query(
      `SELECT line_no, product_id, qty, price, cost_at_sale FROM sale_items
        WHERE tenant_id = $1::uuid AND sale_id = $2
        ORDER BY line_no`,
      [tenantId, dto.id],
    )) as { line_no: number; product_id: string; qty: number; price: string; cost_at_sale: string }[];

    const sent = dto.items ?? dto.sentLines;
    const stored = lines.map((l) => ({ productId: l.product_id, qty: l.qty, priceSatang: satangOf(l.price) }));
    if (sent && goodsKey(sent) !== goodsKey(stored)) throw saleIdReused();

    // The same collapse the write path does, so every array below comes back in the
    // order the original answer had it. A replay that agrees on the values but not on
    // their order is still a different body, and the client diffs bodies.
    const productIds = dto.items
      ? aggregate(dto.items).map((d) => d.productId)
      : [...new Set(lines.map((l) => l.product_id))];
    const stock = (await manager.query(
      `SELECT id, stock FROM products WHERE tenant_id = $1::uuid AND id = ANY($2::uuid[])`,
      [tenantId, productIds],
    )) as { id: string; stock: number }[];
    const stockById = new Map(stock.map((p) => [p.id, p.stock]));

    // The ledger rows this bill wrote, keyed by product so they replay in `productIds`
    // order. `type = 'sale'` is not decoration: a void of this bill writes `'void'`
    // against the same `ref_id`, and returning that as the sale's own movement would
    // tell the client a sale put stock back.
    const movements = (await manager.query(
      `SELECT ${MOVEMENT_COLUMNS} FROM movements
        WHERE tenant_id = $1::uuid AND type = 'sale' AND ref_id = $2`,
      [tenantId, dto.id],
    )) as MovementRow[];
    const movementByProduct = new Map(movements.map((m) => [m.product_id, m]));

    // The ledger as it stands now, like the stock above — a replay moves nothing,
    // and null when the id names a row that is gone.
    const customer =
      rows[0].customer_id === null
        ? []
        : ((await manager.query(
            `SELECT id, points, total_spend FROM customers
              WHERE tenant_id = $1::uuid AND id = $2`,
            [tenantId, rows[0].customer_id],
          )) as CustomerRow[]);
    const mechanic =
      rows[0].mechanic_id === null
        ? []
        : ((await manager.query(
            `SELECT id, total_sales, total_discount, total_markup, credit_balance
               FROM mechanics WHERE tenant_id = $1::uuid AND id = $2`,
            [tenantId, rows[0].mechanic_id],
          )) as MechanicRow[]);

    return {
      id: dto.id,
      receiptNo: rows[0].receipt_no,
      total: money(rows[0].total),
      pointsGranted: rows[0].points_granted,
      date: rows[0].date.toISOString(),
      shiftId: rows[0].shift_id,
      paymentAccountId: rows[0].payment_account_id,
      products: productIds
        .filter((id) => stockById.has(id))
        .map((id) => ({ id, stock: stockById.get(id)! })),
      items: lines.map((l) => ({
        lineNo: l.line_no,
        productId: l.product_id,
        costAtSale: money(l.cost_at_sale),
      })),
      movements: productIds
        .filter((id) => movementByProduct.has(id))
        .map((id) => movementOut(movementByProduct.get(id)!)),
      mechanicCreditBalanceAfter:
        mechanic.length === 0 ? null : money(mechanic[0].credit_balance),
      mechanicAfter: mechanic.length === 0 ? null : mechanicAfter(mechanic[0]),
      customerAfter: customer.length === 0 ? null : customerAfter(customer[0]),
    };
  }

  /** Inserts the header. Returns the date Postgres stamped on it. */
  private async insertSale(
    manager: EntityManager,
    tenantId: string,
    dto: SaleWrite,
    actor: SaleActor,
    receiptNo: string,
    pointsGranted: number,
    shiftId: string | null,
    paymentAccountId: string | null,
  ): Promise<string> {
    const soldOffline = dto.soldOffline === true;
    const dateVal = dto.date
      ? dto.date instanceof Date
        ? dto.date.toISOString()
        : dto.date
      : null;

    const rows = (await this.mapConstraintErrors(() =>
      manager.query(
        `INSERT INTO sales (
         tenant_id, id, receipt_no, subtotal, discount, total, payment_method,
         customer_id, customer_name, mechanic_id, mechanic_name, mechanic_delta,
         points_granted, user_id, device_id, shift_id, sold_offline, date, payment_account_id)
       VALUES ($1::uuid, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, $12, $13, $14::uuid, $15, $16, $17, COALESCE($18::timestamptz, now()), $19)
       RETURNING date`,
        [
          tenantId,
          dto.id,
          receiptNo,
          fromSatang(dto.subtotalSatang),
          fromSatang(dto.discountSatang),
          fromSatang(dto.totalSatang),
          dto.paymentMethod,
          dto.customerId,
          dto.customerName,
          dto.mechanicId,
          dto.mechanicName,
          dto.mechanicDeltaSatang === null
            ? null
            : fromSatang(dto.mechanicDeltaSatang),
          pointsGranted,
          actor.userId,
          actor.deviceId,
          shiftId,
          soldOffline,
          dateVal,
          paymentAccountId,
        ],
      ),
    )) as { date: Date }[];
    return rows[0].date.toISOString();
  }

  /**
   * Turns the two constraint violations a client can actually provoke into the status
   * they deserve. Without this both are `500 INTERNAL_ERROR`, which tells the counter
   * nothing and tells the client nothing it can act on.
   *
   * `23503` is reachable today for an ordinary reason: `customers` and `mechanics`
   * have no write endpoints yet (#17), so a bill naming one that was never imported
   * is a bad request, not a server fault.
   */
  private async mapConstraintErrors<T>(run: () => Promise<T>): Promise<T> {
    try {
      return await run();
    } catch (err) {
      const code = (err as { code?: string })?.code;
      if (code === UNIQUE_VIOLATION) {
        if ((err as { constraint?: string })?.constraint?.includes('receipt_no')) {
          throw new HttpException(
            {
              code: 'RECEIPT_NO_CONFLICT',
              message: 'Receipt number already exists',
            },
            HttpStatus.CONFLICT,
          );
        }
        throw saleIdReused();
      }
      if (code === FOREIGN_KEY_VIOLATION) {
        throw new HttpException(
          {
            code: 'BAD_REQUEST',
            message: `Unknown reference on this sale (${(err as { constraint?: string }).constraint ?? 'foreign key'}).`,
          },
          HttpStatus.BAD_REQUEST,
        );
      }
      throw err;
    }
  }

  /**
   * Inserts the lines, `cost_at_sale` taken from the **same locked read** (ADR-0008).
   * Never re-read outside the transaction — `products.cost` is recomputed by every
   * weighted-average PO receive, so the profit on an old bill would silently change
   * whenever new stock is bought in — and never accepted from the client.
   */
  private async insertLines(
    manager: EntityManager,
    tenantId: string,
    dto: CreateSale,
    locked: LockedProduct[],
  ): Promise<SaleLineOut[]> {
    const byId = new Map(locked.map((p) => [p.id, p]));
    const out: SaleLineOut[] = [];
    for (const line of dto.items) {
      await manager.query(
        `INSERT INTO sale_items (
           tenant_id, sale_id, line_no, product_id, part_no, name, name_th, qty, price, cost_at_sale)
         VALUES ($1::uuid, $2, $3, $4, $5, $6, $7, $8, $9, $10)`,
        [
          tenantId,
          dto.id,
          // The client's own numbering: it is what the receipt in the customer's hand
          // says. The DTO has already refused a bill where two lines share a number,
          // which would collide on `(tenant_id, sale_id, line_no)`.
          line.lineNo,
          line.productId,
          line.partNo ?? byId.get(line.productId)?.part_no ?? null,
          line.name,
          line.nameTH,
          line.qty,
          fromSatang(line.priceSatang),
          byId.get(line.productId)!.cost,
        ],
      );
      out.push({
        lineNo: line.lineNo,
        productId: line.productId,
        costAtSale: money(byId.get(line.productId)!.cost),
      });
    }
    // By line number, not by the order the body listed them: the replay reads these
    // back from `sale_items`, which has no memory of the array order, and the two
    // answers have to be the same body.
    return out.sort((a, b) => a.lineNo - b.lineNo);
  }

  /**
   * One ledger row per product, not per line: `uq_movements_ref` is unique on
   * `(tenant_id, type, ref_id, product_id)`, and a bill listing the same part twice
   * is one movement of the summed quantity.
   */
  private async insertMovements(
    manager: EntityManager,
    tenantId: string,
    saleId: string,
    demands: Demand[],
    locked: LockedProduct[],
    stockAfter: Map<string, number>,
  ): Promise<MovementOut[]> {
    const byId = new Map(locked.map((p) => [p.id, p]));
    const out: MovementOut[] = [];
    for (const d of demands) {
      const p = byId.get(d.productId)!;
      // `RETURNING` rather than a second read: the row's `id` and `date` are the
      // database's, and re-selecting them would be a read of rows this transaction
      // already holds — and one more statement in the sale's open-transaction window.
      const rows = returning<MovementRow>(
        await manager.query(
          `INSERT INTO movements (
           tenant_id, id, product_id, part_no, name, delta, type, stock_after, ref_id)
         VALUES ($1::uuid, $2, $3, $4, $5, $6, 'sale', $7, $8)
       RETURNING ${MOVEMENT_COLUMNS}`,
          [
            tenantId,
            newUuid(),
            d.productId,
            p.part_no,
            p.name,
            -d.qty,
            stockAfter.get(d.productId),
            saleId,
          ],
        ),
      );
      out.push(movementOut(rows[0]));
    }
    return out;
  }
}

const saleIdReused = () =>
  new HttpException(
    { code: 'SALE_ID_REUSED', message: 'A different sale already exists under this id.' },
    HttpStatus.CONFLICT,
  );

/** What was sold, whatever the order of the lines. */
const goodsKey = (lines: GoodsLine[]): string =>
  lines.map((l) => `${l.productId.toLowerCase()} ${l.qty} ${l.priceSatang}`).sort().join();

/**
 * Collapses the bill to one demand per product, keeping the order the lines were
 * asked for so the Thai error reads in the order staff typed.
 *
 * The Dart reference checks each line against the full stock separately, so a bill
 * listing the same part on two lines can pass the check and then underflow. Summing
 * first is the same behaviour for every bill the UI can actually build — it merges
 * lines by product — and it turns that case into the ordinary Thai message instead
 * of a 500.
 */
function aggregate(items: SaleLine[]): Demand[] {
  const byProduct = new Map<string, Demand>();
  for (const [i, line] of items.entries()) {
    const existing = byProduct.get(line.productId);
    if (existing) existing.qty += line.qty;
    else
      byProduct.set(line.productId, {
        productId: line.productId,
        qty: line.qty,
        requestedName: line.name,
        firstLineIndex: i,
      });
  }
  return [...byProduct.values()].sort(
    (a, b) => a.firstLineIndex - b.firstLineIndex,
  );
}

/**
 * The sale path's one stock refusal: `409 INSUFFICIENT_STOCK`, every short line in one
 * Thai message. Exported for the quote path: a quote's free-text line has no product
 * id, so `QuotesService` refuses it with this before the sale path (#616).
 */
export function insufficientStock(
  lines: string[],
  details: { productId: string | null; stock: number | null; requested: number }[],
): HttpException {
  return new HttpException(
    {
      code: 'INSUFFICIENT_STOCK',
      message: `สต็อกไม่พอ:\n${lines.join('\n')}`,
      details,
    },
    HttpStatus.CONFLICT,
  );
}

/**
 * `409 TOTAL_MISMATCH` when the three numbers are more than one satang away from the
 * lines. Exported for the quote path (#27): a quote is refused the same way when it is
 * saved, so a saved quote can always be converted through `SalesService.create`.
 */
export function assertSaleTotals(bill: {
  items: { qty: number; priceSatang: number }[];
  subtotalSatang: number;
  discountSatang: number;
  totalSatang: number;
}): void {
  const computedSubtotal = bill.items.reduce(
    (sum, i) => sum + i.qty * i.priceSatang,
    0,
  );
  const computedTotal = computedSubtotal - bill.discountSatang;
  const off =
    Math.abs(computedSubtotal - bill.subtotalSatang) >
      TOTAL_TOLERANCE_SATANG ||
    Math.abs(computedTotal - bill.totalSatang) > TOTAL_TOLERANCE_SATANG;

  if (off) {
    throw new HttpException(
      {
        code: 'TOTAL_MISMATCH',
        message: 'ยอดเงินไม่ตรงกัน กรุณาทำรายการใหม่',
        details: {
          subtotal: fromSatang(computedSubtotal),
          total: fromSatang(computedTotal),
        },
      },
      HttpStatus.CONFLICT,
    );
  }
}

/** A `NUMERIC` as `pg` hands it back, normalised to the wire shape. */
function money(numeric: string): string {
  return fromSatang(satangOf(numeric));
}

function customerAfter(row: CustomerRow): CustomerAfter {
  return { id: row.id, points: row.points, totalSpend: money(row.total_spend) };
}

/**
 * The `movements` columns every reader of that table returns, in one place so the
 * write path's `RETURNING` and the replay path's `SELECT` cannot drift apart.
 */
export const MOVEMENT_COLUMNS = `id, product_id, part_no, name, delta, type, note, stock_after, date`;

/** A `movements` row on the wire. Shared by the sale and the credit-note paths. */
export function movementOut(row: MovementRow): MovementOut {
  return {
    id: row.id,
    productId: row.product_id,
    partNo: row.part_no,
    name: row.name,
    delta: row.delta,
    type: row.type,
    note: row.note,
    stockAfter: row.stock_after,
    date: row.date.toISOString(),
  };
}

/** A `mechanics` row on the wire — the four totals the server owns, and no alias. */
export function mechanicAfter(row: MechanicRow): MechanicAfter {
  return {
    id: row.id,
    totalSales: money(row.total_sales),
    totalDiscount: money(row.total_discount),
    totalMarkup: money(row.total_markup),
    creditBalance: money(row.credit_balance),
  };
}
