import {
  BadRequestException,
  ConflictException,
  HttpException,
  Inject,
  Injectable,
  NotFoundException,
  Optional,
} from '@nestjs/common';
import { mkdir, rename, rm } from 'node:fs/promises';
import { dirname } from 'node:path';
import type { Logger } from 'pino';
import { InjectQueue } from '@nestjs/bullmq';
import { Queue } from 'bullmq';
import { DataSource, type EntityManager } from 'typeorm';
import { ADMIN_DATA_SOURCE } from '../infra/db.module.js';
import { TenantCache } from '../infra/tenant-cache.service.js';
import { assertValidTenantId, newUuid } from '../common/ids.js';
import {
  DEFAULT_JOB_OPTIONS,
  JOB_TENANT_IMPORT,
  QUEUE_TENANT_IMPORT,
  type TenantImportJobPayload,
} from '../queue/queue.constants.js';
import { AuditService } from './audit.service.js';
import { buildTenantSnapshot } from '../backup/tenant-snapshot.js';
import { importZipPath, preImportExportPath } from '../backup/export-file.js';
import {
  forEachZipImage,
  inspectSnapshotZip,
  snapshotImageKeys,
  writeExportZip,
} from '../backup/snapshot-zip.js';
import { LOGGER } from '../infra/logger.provider.js';
import { processProductImage } from '../product-images/image-pipeline.js';
import { flushImageFiles, productImages } from '../product-images/image-store.js';
import { DOC_NUMBER_REGEX, DOC_PREFIX, type DocType } from '../documents/doc-number.service.js';
import { snapshotProductCategory } from './snapshot-category.js';
import { QR_PAYMENT_METHOD } from '../payment-accounts/payment-accounts.rules.js';
import {
  describeBadDate,
  describeClamp,
  describeDuplicate,
  planClampViolations,
  planBadIds,
  describeBadId,
  describePaymentAccountViolation,
  planDuplicateDocNumbers,
  planPaymentAccountViolations,
  planUnparseableDates,
} from './snapshot-preflight.js';
import { countTombstones, fieldId, planTombstones, TombstonePlan, TOMBSTONE_MARK } from './snapshot-tombstones.js';

/**
 * The shop's backup file: the store keys `SnapshotRepository.exportSnapshot()` (a port of
 * db.js) writes and `BackupProcessor` exports — the only shape a real file has. #185 found
 * this class had been written against invented keys (`sa_purchase_orders`, `sa_shifts`,
 * `sa_parked_sales`, category objects), so a real file lost every PO, shift, drawer entry
 * and parked bill and renamed every category to `Cat-<n>` while answering 201.
 */
export class SnapshotPayload {
  sa_products?: Array<Record<string, unknown>>;
  /** An array of names ordered by position; `{ name, position }` objects are tolerated. */
  sa_categories?: Array<string | Record<string, unknown>>;
  sa_customers?: Array<Record<string, unknown>>;
  sa_mechanics?: Array<Record<string, unknown>>;
  sa_sales?: Array<Record<string, unknown>>;
  sa_returns?: Array<Record<string, unknown>>;
  sa_pos?: Array<Record<string, unknown>>;
  sa_quotes?: Array<Record<string, unknown>>;
  sa_movements?: Array<Record<string, unknown>>;
  sa_suppliers?: Array<Record<string, unknown>>;
  sa_credit_payments?: Array<Record<string, unknown>>;
  /** The one active shift (with nested `entries`), or null. JS shifts carry no `id`. */
  sa_cash_drawer?: Record<string, unknown> | null;
  sa_shift_history?: Array<Record<string, unknown>>;
  /** Parked bills: each element is the cart blob itself. */
  sa_parked?: Array<Record<string, unknown>>;
  sa_settings?: Record<string, unknown>;
  /** QR payment accounts (contract §3), soft-deleted ones included; image as plain base64. */
  sa_payment_accounts?: Array<Record<string, unknown>>;
  __meta?: Record<string, unknown>;
  [key: string]: unknown;
}

export type ImportJobState = 'queued' | 'running' | 'succeeded' | 'failed';

export interface ImportJobResult {
  tombstones: { products: number; customers: number; mechanics: number };
  droppedSuppliers: number;
  /** `replace`: the shop's data was deleted first (owner, `POST /backup/import?mode=replace`). */
  mode?: 'empty-only' | 'replace';
  /**
   * Rows deleted per table: replace mode; in either mode `payment_accounts` only when the
   * file's non-empty `sa_payment_accounts` replaced accounts the shop already had.
   */
  deleted?: Record<string, number>;
  /** The copy of the replaced data, written before the delete (replace mode only). */
  preImportExport?: { file: string; sizeBytes: number; sha256: string };
  /** `doc_counters` rows raised to the imported numbers. */
  docCounters?: number;
  /**
   * Device numbers the file's server-format numbers name but this shop has no device for
   * (e.g. `RC03-…` with devices 01/02): no counter was raised for them, so a device enrolled
   * later under that number would start its series at 0001 again.
   */
  docCounterSkippedDevices?: number[];
  /**
   * A ZIP import's images (contract §4): `imported` passed the sharp pipeline and were
   * written; `missing` = keys products named that the ZIP had no image for; `rejected` = images
   * sharp refused. A product whose image is missing or rejected imports with no image.
   */
  images?: ImportedImageCounts;
}

export interface ImportedImageCounts {
  imported: number;
  missing: number;
  rejected: number;
}

/** A ZIP import's images, written before the transaction: file key → stored key. */
interface ImportedImages {
  keys: Map<string, string>;
  counts: ImportedImageCounts;
}

export interface ImportJobStatus extends Partial<ImportJobResult> {
  jobId: string;
  status: ImportJobState;
  error?: string;
}

/**
 * Who asked for the import, recorded in its `audit_log` row: a platform admin
 * (`POST /platform/tenants/:id/import`, ADR-0005) or the shop's own owner
 * (`POST /backup/import`, Settings → กู้คืนข้อมูล). `import_jobs.requested_by` references
 * `platform_admins`, so an owner's id never goes there — it rides the BullMQ job payload
 * instead, as `TenantExportJobPayload.requestedByUserId` does for the export.
 */
export type ImportRequester = { platformAdminId: string } | { userId: string };

/**
 * Replace mode deletes, children first, everything the snapshot owns plus the review items
 * about it. Kept: tenants, users, devices, audit_log (append-only), import_jobs, settings (the
 * file's `sa_settings` overwrites it), payment_accounts (like settings: replaced only by a file
 * whose `sa_payment_accounts` is non-empty, step 3.5c), idempotency_keys and doc_counters (see
 * `writeSnapshot`), sale_photos (10_SALE_PHOTO_EVIDENCE.md §0 C: no FK to `sales`, so a bill
 * the file brings back under the same id finds its photos again), and refresh_families (login
 * session chains, ADR-0009 addendum 2026-10-22 — not shop data, so an import must not sign
 * everyone out).
 */
const REPLACED_TABLES = [
  'owner_review_items',
  'return_items',
  'returns',
  'sale_items',
  'sales',
  'credit_payments',
  'drawer_entries',
  'shifts',
  'movements',
  'parked_sales',
  'quote_items',
  'quotes',
  'po_items',
  'purchase_orders',
  'suppliers',
  'products',
  'categories',
  'customers',
  'mechanics',
] as const;

/** The tables whose rows make a shop "not empty" (ADR-0005 amendment 2). */
const TRANSACTION_TABLES = ['sales', 'returns', 'purchase_orders', 'credit_payments', 'quotes', 'shifts'] as const;

/** Both sides compared as typed: trimmed, NFC (Thai tone/vowel marks can come in either order). */
function normaliseShopName(v: string): string {
  return v.normalize('NFC').trim();
}

/** Rows the file carries per store — the audit row's `inserted`. */
function snapshotCounts(snapshot: SnapshotPayload): Record<string, number> {
  const out: Record<string, number> = {};
  for (const [key, value] of Object.entries(snapshot)) {
    if (key.startsWith('sa_') && Array.isArray(value)) out[key.slice(3)] = value.length;
  }
  return out;
}

interface Preflight {
  tombstones: TombstonePlan;
  tombstoneCounts: { products: number; customers: number; mechanics: number };
  droppedSuppliers: number;
}

/**
 * Only ever reached on a value pre-flight (`planClampViolations`'s `finite`/`nonNegMoney`/
 * `positiveMoney` checks) has already accepted — `null`/`undefined` still default to 0 (the
 * same "absent" semantics pre-flight itself uses), but a *present* value that does not parse
 * now throws instead of silently becoming 0 (#239 review). This is defence in depth: getting
 * here on bad data means pre-flight's money coverage missed a field, and #22's lesson is that
 * a clamp on unvalidated input is exactly how that kind of gap stays invisible.
 */
function round2(v: unknown): number {
  if (v == null) return 0;
  const num = typeof v === 'number' ? v : parseFloat(String(v));
  if (isNaN(num)) {
    throw new Error(`round2: unparseable money value ${JSON.stringify(v)} reached the write path — pre-flight should have refused it`);
  }
  return Math.round(num * 100) / 100;
}

/** Only reached once pre-flight has already refused an unparseable value — never a fallback. */
function parseDate(v: unknown): Date {
  if (!v) return new Date();
  if (v instanceof Date) return v;
  const d = new Date(String(v));
  return isNaN(d.getTime()) ? new Date() : d;
}

/** Postgres unique-violation (23505) on the named constraint. */
function isUniqueViolationOn(err: unknown, constraint: string): boolean {
  const e = err as { code?: string; constraint?: string } | null;
  return e?.code === '23505' && e?.constraint === constraint;
}

/**
 * #239 review: a worker crash or a BullMQ-detected stall can leave `import_jobs.status`
 * stuck at `'queued'`/`'running'` forever — nothing ever transitions it, and
 * `uq_import_jobs_active` then refuses every future import for that tenant. `createJob`
 * treats an in-flight row older than this as abandoned before it tries to insert a new one.
 *
 * 30 minutes against a measured worst case of well under two: 6.4 s/2 MiB locally, so a
 * 10 MiB file (`IMPORT_BODY_LIMIT`) is ≈32 s; `DEFAULT_JOB_OPTIONS` retries up to 3 times
 * with exponential-jitter backoff (≤ 1 + 2 + 4 s between attempts), so a job that is
 * genuinely still working — including through two retries — finishes in ≈100 s. 30 minutes
 * is deliberately far past that: it should only ever fire for a worker that is truly gone,
 * never for one that is merely slow.
 */
const STALE_JOB_CEILING_MINUTES = 30;

@Injectable()
export class TenantImportService {
  constructor(
    @Inject(ADMIN_DATA_SOURCE) private readonly adminDs: DataSource,
    private readonly auditService: AuditService,
    private readonly cache: TenantCache,
    @InjectQueue(QUEUE_TENANT_IMPORT) private readonly importQueue: Queue,
    @Optional() @Inject(LOGGER) private readonly logger?: Logger,
  ) {}

  // ── §9 step 2: pre-flight — reads the snapshot (+ one existence check), writes nothing ──
  private async preflight(tenantId: string, snapshot: SnapshotPayload, replace = false): Promise<Preflight> {
    if (!snapshot.__meta) {
      throw new BadRequestException('ไฟล์สำรองไม่ถูกต้อง — ไม่พบข้อมูล __meta');
    }

    // #616: ids are UUIDs and legacy-app snapshots are no longer supported — refuse first, so
    // a legacy file reports its id problem rather than a side effect of it.
    const badIds = planBadIds(snapshot as Record<string, unknown>);
    if (badIds.length > 0) {
      throw new BadRequestException({
        code: 'INVALID_ID',
        message:
          `Pre-flight failed: ${badIds.length} id(s) are not lowercase UUIDs, first: ${badIds[0].table}.${badIds[0].field}. ` +
          `Snapshots from the old app are no longer supported — only a snapshot exported from this server can be imported. ` +
          badIds.slice(0, 10).map(describeBadId).join('; '),
        details: { field: `${badIds[0].table}.${badIds[0].field}`, count: badIds.length },
      });
    }

    // 1. Verify tenant already has no transactional rows — unless the owner asked to replace
    //    them. Checked again inside the write transaction (`writeSnapshot`).
    if (!replace) await this.assertNoTransactions(this.adminDs, tenantId);

    // 2. Pre-flight scan
    const products = snapshot.sa_products || [];
    for (const p of products) {
      const stock = Number(p.stock ?? 0);
      if (stock < 0) {
        throw new BadRequestException(`Pre-flight failed: product '${p.name || p.id}' has negative stock (${stock})`);
      }
    }
    // `uq_products_partno_ci` (#16) refuses two live part numbers that differ only by case; a
    // deleted part may share its number with the one entered again. Drift has no such constraint, so a
    // real backup can hold them; without this the import dies mid-transaction as a 500.
    // The part number is derived exactly as the insert below derives it, and a repeated
    // id is not a clash (the insert keeps the first and skips the rest).
    const idsByPartNo = new Map<string, Set<string>>();
    for (const p of products) {
      if ((p.deletedAt ?? p.deleted_at) != null) continue;
      const id = String(p.id);
      const key = String(p.partNo || p.part_no || id).toLowerCase();
      idsByPartNo.set(key, (idsByPartNo.get(key) ?? new Set()).add(id));
    }
    for (const [partNo, ids] of idsByPartNo) {
      if (ids.size > 1) {
        throw new BadRequestException(
          `Pre-flight failed: products ${[...ids].map((id) => `'${id}'`).join(', ')} share part number '${partNo}' (case-insensitive)`,
        );
      }
    }

    const categories = snapshot.sa_categories || [];
    for (let i = 0; i < categories.length; i++) {
      const cat = categories[i];
      if (cat && typeof cat === 'object' && cat.position != null && !Number.isFinite(Number(cat.position))) {
        throw new BadRequestException(
          `Pre-flight failed: category '${String(cat.name)}' has a non-numeric position (${String(cat.position)})`,
        );
      }
    }

    // #239 item 1: a document number two different rows share raises the DB's own
    // `UNIQUE (tenant_id, …)` mid-transaction as an unnamed 23505 — refuse here instead,
    // naming every id that collides.
    const duplicateNumbers = planDuplicateDocNumbers(snapshot);
    if (duplicateNumbers.length > 0) {
      throw new BadRequestException(`Pre-flight failed: duplicate document numbers — ${duplicateNumbers.map(describeDuplicate).join('; ')}`);
    }

    // #239 item 2: `parseDate()` used to fall back to `new Date()` on anything it could not
    // read, moving a bill into *import time* with no error — refuse here instead.
    const badDates = planUnparseableDates(snapshot);
    if (badDates.length > 0) {
      throw new BadRequestException(`Pre-flight failed: unparseable dates — ${badDates.map(describeBadDate).join('; ')}`);
    }

    // #239 item 3 (the #22 lesson applied to import): a negative balance/points/`minStock`,
    // a sale/return/PO/quote line's `qty` of zero, negative, non-integer or missing, or a
    // money field (`round2()` used to turn a NaN one into 0 for every price/cost/total in
    // the file — review round after the first cut of this fix) — all used to clamp or
    // silently default with no error. Refuse before the importer's own clamp/round ever runs.
    const clampViolations = planClampViolations(snapshot);
    if (clampViolations.length > 0) {
      throw new BadRequestException(`Pre-flight failed: values needing a clamp are refused instead — ${clampViolations.map(describeClamp).join('; ')}`);
    }

    // QR payment accounts: judged by the API's own rules, and the shop-wide ones (one
    // default, five active) — the table's CHECKs and default index would otherwise 500.
    const accountViolations = planPaymentAccountViolations(snapshot);
    if (accountViolations.length > 0) {
      throw new BadRequestException(
        `Pre-flight failed: invalid payment accounts — ${accountViolations.map(describePaymentAccountViolation).join('; ')}`,
      );
    }

    // #238: references to rows the shop hard-deleted become soft-deleted tombstones. A
    // reference no tombstone can be named for — or a credit note with no bill — is refused
    // here, with the ids, instead of dying on a foreign key mid-transaction as a 500.
    const tombstones = planTombstones(snapshot);
    // #252 review: a row missing its own required reference id entirely (never `String(undefined)`).
    if (tombstones.missingRefs.length > 0) {
      throw new BadRequestException(`Pre-flight failed: rows are missing a required reference id: ${tombstones.missingRefs.join(', ')}`);
    }
    if (tombstones.unnamed.length > 0) {
      throw new BadRequestException(`Pre-flight failed: history references rows missing from the file with no name to keep: ${tombstones.unnamed.join(', ')}`);
    }
    if (tombstones.returnsWithoutSale.length > 0) {
      throw new BadRequestException(`Pre-flight failed: credit notes reference bills missing from the file: ${tombstones.returnsWithoutSale.join(', ')}`);
    }

    return {
      tombstones,
      tombstoneCounts: countTombstones(tombstones),
      droppedSuppliers: tombstones.droppedSuppliers.length,
    };
  }

  private async assertNoTransactions(runner: DataSource | EntityManager, tenantId: string): Promise<void> {
    for (const table of TRANSACTION_TABLES) {
      const res = await runner.query(`SELECT count(*)::int AS n FROM ${table} WHERE tenant_id = $1`, [tenantId]);
      if (res[0].n > 0) {
        throw new ConflictException({
          code: 'TENANT_NOT_EMPTY',
          message: `Tenant already has transaction data in table '${table}' — import rejected`,
        });
      }
    }
  }

  // ── §9 steps 3-4: the single-transaction import ──────────────────────────────────────
  /**
   * `jobId`, when given, is `processJob`'s — the row's `status = 'succeeded'` (+ `result`,
   * cleared `payload`) is written as the transaction's own last statement (#239 review),
   * atomically with the business data, via `manager` (never `this.adminDs`). A crash between
   * this `COMMIT` and some separate follow-up write can therefore never happen — there is no
   * separate write: either both commit or neither does. `importSnapshot()` (the synchronous,
   * no-job convenience wrapper) calls this with no `jobId` and skips the update entirely —
   * there is no `import_jobs` row for it to touch.
   */
  private async writeSnapshot(
    tenantId: string,
    snapshot: SnapshotPayload,
    requester: ImportRequester,
    ip: string | undefined,
    plan: Preflight,
    jobId?: string,
    replace = false,
    images?: ImportedImages,
  ): Promise<ImportJobResult> {
    const { tombstones, tombstoneCounts, droppedSuppliers } = plan;
    const droppedSupplierIds = new Set(tombstones.droppedSuppliers);
    const products = snapshot.sa_products || [];
    const categories = snapshot.sa_categories || [];
    const result: ImportJobResult = {
      tombstones: tombstoneCounts,
      droppedSuppliers,
      mode: replace ? 'replace' : 'empty-only',
      ...(images ? { images: images.counts } : {}),
    };

    await this.adminDs.transaction(async (manager) => {
      // REPEATABLE READ: the replace mode's copy of the old data, the emptiness check and the
      // DELETEs all read one snapshot. A sale that commits meanwhile touches rows this
      // transaction deletes (product stock, its shift, a foreign key the delete breaks), so
      // Postgres fails one of the two (40001 / 23503) — this job is then retried by BullMQ — or
      // the sale is refused after the commit because its product is gone. It is never deleted
      // without being in the copy. Must be the transaction's first statement.
      await manager.query(`SET TRANSACTION ISOLATION LEVEL REPEATABLE READ`);
      // One importer per tenant at a time, on top of `uq_import_jobs_active`.
      await manager.query(`SELECT id FROM tenants WHERE id = $1 FOR UPDATE`, [tenantId]);

      if (!replace) {
        // Pre-flight's check ran before the job waited in the queue: repeat it here.
        await this.assertNoTransactions(manager, tenantId);
      } else {
        // The shop's way back: its current data, in the export's own shape (the backup ZIP, its
        // images included — their files are only removed after this transaction commits),
        // before any DELETE.
        if (!jobId) throw new Error('replace mode needs an import job id');
        const { snapshot: before } = await buildTenantSnapshot(manager, tenantId);
        const file = preImportExportPath(tenantId, jobId);
        const { sizeBytes, sha256 } = await writeExportZip(file, before, tenantId);
        result.preImportExport = { file, sizeBytes, sha256 };

        const deleted: Record<string, number> = {};
        for (const table of REPLACED_TABLES) {
          const rows = await manager.query(
            `WITH d AS (DELETE FROM ${table} WHERE tenant_id = $1 RETURNING 1) SELECT count(*)::int AS n FROM d`,
            [tenantId],
          );
          deleted[table] = rows[0].n;
        }
        // Carried-forward unknown `sa_*` stores belonged to the replaced data.
        const meta = await manager.query(
          `WITH d AS (DELETE FROM tenant_meta WHERE tenant_id = $1 AND key LIKE 'unknownstore:%' RETURNING 1)
           SELECT count(*)::int AS n FROM d`,
          [tenantId],
        );
        deleted.tenant_meta = meta[0].n;
        result.deleted = deleted;
      }

      // 3.1 Categories
      const categoryNames = new Set<string>();
      for (let i = 0; i < categories.length; i++) {
        const cat = categories[i];
        const entry = typeof cat === 'string' ? { name: cat } : (cat ?? {});
        if (entry.name == null) continue;
        const name = String(entry.name);
        const pos = Number(entry.position ?? i);
        categoryNames.add(name);
        await manager.query(
          `INSERT INTO categories (tenant_id, name, position)
           VALUES ($1, $2, $3)
           ON CONFLICT (tenant_id, name) DO UPDATE SET position = EXCLUDED.position`,
          [tenantId, name, pos],
        );
      }
      // 01 §9: a category products still name but the list lost is created (after the
      // listed ones), never left as an orphan — Drift's deleteCategory never touched products.
      let nextPosition = categories.length;
      for (const name of new Set(products.map(snapshotProductCategory))) {
        if (categoryNames.has(name)) continue;
        await manager.query(
          `INSERT INTO categories (tenant_id, name, position)
           VALUES ($1, $2, $3)
           ON CONFLICT (tenant_id, name) DO NOTHING`,
          [tenantId, name, nextPosition++],
        );
      }

      // 3.2 Products. Pre-flight already refused a negative `stock`/`minStock`, so `Math.floor`
      // here rounds off float noise only — it is not a clamp on unvalidated input (#239 item 3).
      for (const p of products) {
        const id = String(p.id);
        const partNo = String(p.partNo || p.part_no || id);
        const name = String(p.name || '');
        const nameTh = String(p.nameTH || p.name_th || name);
        const category = snapshotProductCategory(p);
        const brand = String(p.brand || 'ทั่วไป');
        const price = round2(p.price);
        const cost = round2(p.cost);
        const stock = Math.floor(Number(p.stock ?? 0));
        const minStock = Math.floor(Number(p.minStock ?? p.min_stock ?? 0));
        const compat = p.compat ? String(p.compat) : null;
        // #239 item 4: a deleted part comes back deleted. Pre-flight already refused an
        // unparseable value.
        const deletedAtRaw = p.deletedAt ?? p.deleted_at;
        const deletedAt = deletedAtRaw != null ? parseDate(deletedAtRaw) : null;
        // Contract §4: only an image this job wrote from the ZIP — re-encoded, so under its
        // recomputed key. A legacy JSON import (or a key the ZIP lacks) gets none.
        const imageKey = (typeof p.imageKey === 'string' && images?.keys.get(p.imageKey)) || null;

        await manager.query(
          `INSERT INTO products (tenant_id, id, part_no, name, name_th, category, brand, price, cost, stock, min_stock, compat, image_key, updated_at, deleted_at)
           VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, $12, $13, clock_timestamp(), $14)
           ON CONFLICT (tenant_id, id) DO NOTHING`,
          [tenantId, id, partNo, name, nameTh, category, brand, price, cost, stock, minStock, compat, imageKey, deletedAt],
        );
      }

      // 3.2b Product tombstones (#238): soft-deleted, so `uq_products_partno(_ci)` — both
      // partial on `deleted_at IS NULL` — never compare them with a live part number.
      // #252 review: no `ON CONFLICT DO NOTHING` — the plan guarantees a tombstone id is
      // never a live product id, so a conflict here means the plan is wrong and must fail
      // loudly, not silently keep whichever row got there first.
      for (const t of tombstones.products) {
        await manager.query(
          `INSERT INTO products (tenant_id, id, part_no, name, name_th, category, brand, price, cost, stock, min_stock, updated_at, deleted_at)
           VALUES ($1, $2, $3, $4, $5, $6, $7, 0, 0, 0, 0, clock_timestamp(), clock_timestamp())`,
          [tenantId, t.id, t.partNo, t.name, t.nameTh, snapshotProductCategory({}), TOMBSTONE_MARK],
        );
      }

      // 3.3 Suppliers. #252 (owner, 2026-09-15): a row whose product is gone and not
      // otherwise tombstoned (`tombstones.droppedSuppliers`) is skipped, not inserted — see
      // snapshot-tombstones.ts.
      const suppliers = snapshot.sa_suppliers || [];
      for (const sup of suppliers) {
        const id = String(sup.id);
        if (droppedSupplierIds.has(id)) continue;
        const productId = fieldId(sup, 'productId', 'product_id')!;
        const name = String(sup.name || '');
        const unitCost = round2(sup.unitCost || sup.unit_cost);
        const freight = round2(sup.freight);
        await manager.query(
          `INSERT INTO suppliers (tenant_id, id, product_id, name, unit_cost, freight)
           VALUES ($1, $2, $3, $4, $5, $6)
           ON CONFLICT (tenant_id, id) DO NOTHING`,
          [tenantId, id, productId, name, unitCost, freight],
        );
      }

      // 3.4 Customers. #239 item 4: a customer the shop soft-deleted in Drift (schema v2's
      // `deletedAt`) but is still present in the file imports soft-deleted, not live — the
      // ledger values (points/spend) are the real ones, only `deleted_at` differs from a
      // tombstone (which invents zeroed placeholder rows for ids absent from the file).
      const customers = snapshot.sa_customers || [];
      for (const c of customers) {
        const id = String(c.id);
        const code = String(c.code || `CUS-${id}`);
        const name = String(c.name || '');
        const nameTh = String(c.nameTH || c.name_th || name);
        const phone = c.phone ? String(c.phone) : null;
        const address = c.address ? String(c.address) : null;
        const points = Math.floor(Number(c.points ?? 0));
        const totalSpend = round2(c.totalSpend || c.total_spend);
        const createdAt = parseDate(c.createdAt || c.created_at);
        const deletedAtRaw = c.deletedAt ?? c.deleted_at;
        const deletedAt = deletedAtRaw != null ? parseDate(deletedAtRaw) : null;

        await manager.query(
          `INSERT INTO customers (tenant_id, id, code, name, name_th, phone, address, points, total_spend, created_at, deleted_at)
           VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11)
           ON CONFLICT (tenant_id, id) DO NOTHING`,
          [tenantId, id, code, name, nameTh, phone, address, points, totalSpend, createdAt, deletedAt],
        );
      }

      // 3.4b Customer tombstones (#238): zero points/spend, code `import-tombstone:<id>`.
      // #252 review: no `ON CONFLICT DO NOTHING` — see the product tombstone note above.
      for (const t of tombstones.customers) {
        await manager.query(
          `INSERT INTO customers (tenant_id, id, code, name, name_th, points, total_spend, deleted_at)
           VALUES ($1, $2, $3, $4, $4, 0, 0, clock_timestamp())`,
          [tenantId, t.id, t.code, t.name],
        );
      }

      // 3.5 Mechanics. #239 item 4: same rule as customers above.
      const mechanics = snapshot.sa_mechanics || [];
      for (const m of mechanics) {
        const id = String(m.id);
        const code = String(m.code || `M-${id}`);
        const name = String(m.name || '');
        const nameTh = m.nameTH || m.name_th ? String(m.nameTH || m.name_th) : null;
        const nickname = m.nickname ? String(m.nickname) : null;
        const shopName = m.shopName || m.shop_name ? String(m.shopName || m.shop_name) : null;
        const phone = m.phone ? String(m.phone) : null;
        const note = m.note ? String(m.note) : null;
        const creditLimit = round2(m.creditLimit || m.credit_limit);
        const creditBalance = round2(m.creditBalance || m.credit_balance);
        const totalSales = round2(m.totalSales || m.total_sales);
        const totalCredit = round2(m.totalCredit || m.total_credit);
        const totalDiscount = round2(m.totalDiscount || m.total_discount);
        const totalMarkup = round2(m.totalMarkup || m.total_markup);
        const createdAt = parseDate(m.createdAt || m.created_at);
        const deletedAtRaw = m.deletedAt ?? m.deleted_at;
        const deletedAt = deletedAtRaw != null ? parseDate(deletedAtRaw) : null;

        await manager.query(
          `INSERT INTO mechanics (tenant_id, id, code, name, name_th, nickname, shop_name, phone, note, credit_limit, credit_balance, total_sales, total_credit, total_discount, total_markup, created_at, deleted_at)
           VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, $12, $13, $14, $15, $16, $17)
           ON CONFLICT (tenant_id, id) DO NOTHING`,
          [
            tenantId, id, code, name, nameTh, nickname, shopName, phone, note,
            creditLimit, creditBalance, totalSales, totalCredit, totalDiscount, totalMarkup, createdAt, deletedAt,
          ],
        );
      }

      // 3.5b Mechanic tombstones (#238): zero balance and totals, code `import-tombstone:<id>`,
      // written explicitly (like the customer tombstone above) rather than left to the
      // column defaults. #252 review: no `ON CONFLICT DO NOTHING` — see the product note above.
      for (const t of tombstones.mechanics) {
        await manager.query(
          `INSERT INTO mechanics (tenant_id, id, code, name, credit_limit, credit_balance, total_sales, total_credit, total_discount, total_markup, deleted_at)
           VALUES ($1, $2, $3, $4, 0, 0, 0, 0, 0, 0, clock_timestamp())`,
          [tenantId, t.id, t.code, t.name],
        );
      }

      // 3.5c QR payment accounts (contract §3), before the sales that name them. Treated like
      // `settings`: only a file whose store is a NON-EMPTY array replaces the shop's accounts,
      // in both modes. An absent or empty store (an older export, a shop that never set one
      // up) keeps them — an import must not silently wipe the owner's QR setup. The delete is
      // FK-safe: empty-only mode has no bill yet (checked above), replace mode already deleted
      // `sales`. Pre-flight already validated every row.
      const paymentAccountIds = new Set<string>();
      const fileAccounts = Array.isArray(snapshot.sa_payment_accounts) ? snapshot.sa_payment_accounts : [];
      if (fileAccounts.length > 0) {
        const rows = await manager.query(
          `WITH d AS (DELETE FROM payment_accounts WHERE tenant_id = $1 RETURNING 1) SELECT count(*)::int AS n FROM d`,
          [tenantId],
        );
        if (replace || rows[0].n > 0) result.deleted = { ...result.deleted, payment_accounts: rows[0].n };
        for (const a of fileAccounts) {
          const id = String(a.id);
          const kind = String(a.kind);
          const imageBase64 = a.imageBase64 ?? a.image_base64;
          const deletedAtRaw = a.deletedAt ?? a.deleted_at;
          const deletedAt = deletedAtRaw != null ? parseDate(deletedAtRaw) : null;
          await manager.query(
            `INSERT INTO payment_accounts
               (tenant_id, id, nickname, bank_code, kind, promptpay_id, image, image_mime,
                is_default, sort_order, created_at, updated_at, deleted_at)
             VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, clock_timestamp(), $12)`,
            [
              tenantId,
              id,
              String(a.nickname).trim(),
              String(a.bankCode ?? a.bank_code),
              kind,
              kind === 'promptpay' ? String(a.promptpayId ?? a.promptpay_id) : null,
              kind === 'image' ? Buffer.from(String(imageBase64), 'base64') : null,
              kind === 'image' ? String(a.imageMime ?? a.image_mime) : null,
              // A deleted row is never the default (`DELETE /payment-accounts/:id` clears it).
              deletedAt === null && (a.isDefault ?? a.is_default) === true,
              Number(a.sortOrder ?? a.sort_order ?? 0),
              parseDate(a.createdAt ?? a.created_at),
              deletedAt,
            ],
          );
          paymentAccountIds.add(id);
        }
      }

      // Who and where a bill, a shift or a drawer entry was made, and the shift its money is in.
      // An id this shop (or this file) does not have is left out: the file may be another shop's.
      const drawer = snapshot.sa_cash_drawer;
      const shifts: Array<{ sh: Record<string, unknown>; fromDrawer: boolean }> = [
        ...(drawer && typeof drawer === 'object' ? [{ sh: drawer, fromDrawer: true }] : []),
        ...(snapshot.sa_shift_history || []).map((sh) => ({ sh, fromDrawer: false })),
      ];
      const shiftIds = new Set(shifts.map(({ sh }) => String(sh.id)));
      const idsOf = async (table: 'users' | 'devices') =>
        new Set(
          ((await manager.query(`SELECT id FROM ${table} WHERE tenant_id = $1`, [tenantId])) as { id: string }[]).map((r) => r.id),
        );
      const [userIds, deviceIds] = [await idsOf('users'), await idsOf('devices')];
      const known = (ids: Set<string>, row: Record<string, unknown>, camelKey: string, snakeKey: string): string | null => {
        const ref = fieldId(row, camelKey, snakeKey);
        return ref !== null && ids.has(ref) ? ref : null;
      };

      // 3.6 Sales & SaleItems. Pre-flight already refused a negative `pointsGranted` and any
      // line `qty` that was not a positive whole number (#239 item 3).
      const sales = snapshot.sa_sales || [];
      for (const s of sales) {
        const id = String(s.id);
        const receiptNo = String(s.receiptNo || s.receipt_no || `RC-${id}`);
        const subtotal = round2(s.subtotal);
        const discount = round2(s.discount);
        const total = round2(s.total);
        const paymentMethod = String(s.paymentMethod || s.payment_method || 'เงินสด');
        const customerId = fieldId(s, 'customerId', 'customer_id');
        const customerName = s.customerName || s.customer_name ? String(s.customerName || s.customer_name) : null;
        const mechanicId = fieldId(s, 'mechanicId', 'mechanic_id');
        const mechanicName = s.mechanicName || s.mechanic_name ? String(s.mechanicName || s.mechanic_name) : null;
        const mechanicDelta = s.mechanicDelta != null ? round2(s.mechanicDelta) : null;
        const pointsGranted = Math.floor(Number(s.pointsGranted ?? s.points_granted ?? 0));
        const date = parseDate(s.date);
        const voided = Boolean(s.voided);
        const voidedAt = s.voidedAt ? parseDate(s.voidedAt) : null;
        // Contract §3: an account the file does not carry is NULL, as is an account on a
        // bill that is not `โอน/QR` (the `ck_sales_payment_account_qr` CHECK) — the bill
        // itself is never refused for it.
        const accountRef = fieldId(s, 'paymentAccountId', 'payment_account_id');
        const paymentAccountId =
          accountRef !== null && paymentAccountIds.has(accountRef) && paymentMethod === QR_PAYMENT_METHOD
            ? accountRef
            : null;

        await manager.query(
          `INSERT INTO sales (tenant_id, id, receipt_no, subtotal, discount, total, payment_method, customer_id, customer_name, mechanic_id, mechanic_name, mechanic_delta, points_granted, date, voided, voided_at, payment_account_id, shift_id, user_id, device_id, sold_offline, void_reason)
           VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, $12, $13, $14, $15, $16, $17, $18, $19, $20, $21, $22)
           ON CONFLICT (tenant_id, id) DO NOTHING`,
          [
            tenantId, id, receiptNo, subtotal, discount, total, paymentMethod,
            customerId, customerName, mechanicId, mechanicName, mechanicDelta,
            pointsGranted, date, voided, voidedAt, paymentAccountId,
            known(shiftIds, s, 'shiftId', 'shift_id'), known(userIds, s, 'userId', 'user_id'),
            known(deviceIds, s, 'deviceId', 'device_id'), (s.soldOffline ?? s.sold_offline) === true,
            s.voidReason || s.void_reason ? String(s.voidReason || s.void_reason) : null,
          ],
        );

        const items = (s.items as Array<Record<string, unknown>>) || [];
        for (let i = 0; i < items.length; i++) {
          const item = items[i];
          const lineNo = i + 1;
          const productId = String(item.productId || item.product_id);
          const partNo = item.partNo || item.part_no ? String(item.partNo || item.part_no) : null;
          const name = String(item.name || '');
          const nameTh = item.nameTH || item.name_th ? String(item.nameTH || item.name_th) : null;
          const qty = Math.floor(Number(item.qty));
          const price = round2(item.price);
          // The file carries the cost at sale as `cost` (exportSnapshot, ADR-0008).
          const costRaw = item.costAtSale ?? item.cost;
          const costAtSale = costRaw != null ? round2(costRaw) : null;

          await manager.query(
            `INSERT INTO sale_items (tenant_id, sale_id, line_no, product_id, part_no, name, name_th, qty, price, cost_at_sale)
             VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10)
             ON CONFLICT (tenant_id, sale_id, line_no) DO NOTHING`,
            [tenantId, id, lineNo, productId, partNo, name, nameTh, qty, price, costAtSale],
          );
        }
      }

      // 3.7 Returns & ReturnItems
      const returns = snapshot.sa_returns || [];
      for (const r of returns) {
        const id = String(r.id);
        const cnNo = String(r.cnNo || r.cn_no || `CN-${id}`);
        // Non-null: every return whose sale is absent or unnamed is in `returnsWithoutSale`,
        // refused in pre-flight above.
        const saleId = fieldId(r, 'saleId', 'sale_id')!;
        const receiptNo = String(r.receiptNo || r.receipt_no || '');
        const refundSubtotal = round2(r.refundSubtotal || r.refund_subtotal);
        const refundDiscount = round2(r.refundDiscount || r.refund_discount);
        const refundTotal = round2(r.refundTotal || r.refund_total);
        const refundMethod = String(r.refundMethod || r.refund_method || 'เงินสด');
        const reason = String(r.reason || '');
        const customerId = fieldId(r, 'customerId', 'customer_id');
        const mechanicId = fieldId(r, 'mechanicId', 'mechanic_id');
        const mechanicName = r.mechanicName || r.mechanic_name ? String(r.mechanicName || r.mechanic_name) : null;
        const date = parseDate(r.date);

        await manager.query(
          `INSERT INTO returns (tenant_id, id, cn_no, sale_id, receipt_no, refund_subtotal, refund_discount, refund_total, refund_method, reason, customer_id, mechanic_id, mechanic_name, date, shift_id)
           VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, $12, $13, $14, $15)
           ON CONFLICT (tenant_id, id) DO NOTHING`,
          [
            tenantId, id, cnNo, saleId, receiptNo, refundSubtotal, refundDiscount,
            refundTotal, refundMethod, reason, customerId, mechanicId, mechanicName, date,
            known(shiftIds, r, 'shiftId', 'shift_id'),
          ],
        );

        const items = (r.items as Array<Record<string, unknown>>) || [];
        for (let i = 0; i < items.length; i++) {
          const item = items[i];
          const lineNo = i + 1;
          const productId = String(item.productId || item.product_id);
          const name = String(item.name || '');
          const qty = Math.floor(Number(item.qty));
          const price = round2(item.price);
          const originalQty = item.originalQty != null ? Number(item.originalQty) : null;
          const costRaw = item.costAtSale ?? item.cost;

          await manager.query(
            `INSERT INTO return_items (tenant_id, return_id, line_no, product_id, name, qty, price, original_qty, cost_at_sale)
             VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9)
             ON CONFLICT (tenant_id, return_id, line_no) DO NOTHING`,
            [tenantId, id, lineNo, productId, name, qty, price, originalQty, costRaw != null ? round2(costRaw) : null],
          );
        }
      }

      // 3.8 CreditPayments
      const creditPayments = snapshot.sa_credit_payments || [];
      for (const cp of creditPayments) {
        const id = String(cp.id);
        const receiptNo = String(cp.receiptNo || cp.receipt_no || `CP-${id}`);
        // Non-null: a row with no mechanic id at all is in `missingRefs`, refused above.
        const mechanicId = fieldId(cp, 'mechanicId', 'mechanic_id')!;
        const amount = round2(cp.amount);
        const note = cp.note ? String(cp.note) : null;
        const date = parseDate(cp.date);
        // The JS app stored the method on the payment and its drawer summed
        // `p.method === 'เงินสด'`; the Drift port has no such column, so a snapshot
        // from either one may or may not carry it. Left NULL when it does not —
        // #24's migration explains why that is not defaulted to cash.
        const paymentMethod = cp.method ? String(cp.method) : null;

        await manager.query(
          `INSERT INTO credit_payments (tenant_id, id, receipt_no, mechanic_id, amount, payment_method, note, date, shift_id)
           VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9)
           ON CONFLICT (tenant_id, id) DO NOTHING`,
          [tenantId, id, receiptNo, mechanicId, amount, paymentMethod, note, date, known(shiftIds, cp, 'shiftId', 'shift_id')],
        );
      }

      // 3.9 PurchaseOrders & PoItems
      const pos = snapshot.sa_pos || [];
      for (const po of pos) {
        const id = String(po.id);
        const poNo = String(po.poNo || po.po_no || `PO-${id}`);
        const supplier = String(po.supplier || '');
        const status = String(po.status || 'open');
        const createdAt = parseDate(po.createdAt || po.created_at);
        const receivedAt = po.receivedAt || po.received_at ? parseDate(po.receivedAt || po.received_at) : null;
        const cancelledAt = po.cancelledAt || po.cancelled_at ? parseDate(po.cancelledAt || po.cancelled_at) : null;

        await manager.query(
          `INSERT INTO purchase_orders (tenant_id, id, po_no, supplier, status, created_at, received_at, cancelled_at)
           VALUES ($1, $2, $3, $4, $5, $6, $7, $8)
           ON CONFLICT (tenant_id, id) DO NOTHING`,
          [tenantId, id, poNo, supplier, status, createdAt, receivedAt, cancelledAt],
        );

        const items = (po.items as Array<Record<string, unknown>>) || [];
        for (let i = 0; i < items.length; i++) {
          const item = items[i];
          const lineNo = i + 1;
          const partNo = String(item.partNo || item.part_no || '');
          const name = String(item.name || '');
          const qty = Math.floor(Number(item.qty));
          const cost = round2(item.cost);

          await manager.query(
            `INSERT INTO po_items (tenant_id, po_id, line_no, part_no, name, qty, cost)
             VALUES ($1, $2, $3, $4, $5, $6, $7)
             ON CONFLICT (tenant_id, po_id, line_no) DO NOTHING`,
            [tenantId, id, lineNo, partNo, name, qty, cost],
          );
        }
      }

      // 3.10 Quotes & QuoteItems
      const quotes = snapshot.sa_quotes || [];
      for (const q of quotes) {
        const id = String(q.id);
        const quoteNo = String(q.quoteNo || q.quote_no || `QT-${id}`);
        const status = String(q.status || 'open');
        const date = parseDate(q.date);
        const validUntil = parseDate(q.validUntil || q.valid_until || new Date(date.getTime() + 30 * 86400 * 1000));
        const convertedAt = q.convertedAt || q.converted_at ? parseDate(q.convertedAt || q.converted_at) : null;
        const convertedSaleId = q.convertedSaleId || q.converted_sale_id ? String(q.convertedSaleId || q.converted_sale_id) : null;
        const subtotal = q.subtotal != null ? round2(q.subtotal) : null;
        const discount = q.discount != null ? round2(q.discount) : null;
        const total = q.total != null ? round2(q.total) : null;
        const customerName = q.customerName || q.customer_name ? String(q.customerName || q.customer_name) : null;
        const customerPhone = q.customerPhone || q.customer_phone ? String(q.customerPhone || q.customer_phone) : null;
        const notes = q.notes ? String(q.notes) : null;
        const validDays = q.validDays != null ? Number(q.validDays) : null;

        await manager.query(
          `INSERT INTO quotes (tenant_id, id, quote_no, status, date, valid_until, converted_at, converted_sale_id, subtotal, discount, total, customer_name, customer_phone, notes, valid_days)
           VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, $12, $13, $14, $15)
           ON CONFLICT (tenant_id, id) DO NOTHING`,
          [
            tenantId, id, quoteNo, status, date, validUntil, convertedAt, convertedSaleId,
            subtotal, discount, total, customerName, customerPhone, notes, validDays,
          ],
        );

        const items = (q.items as Array<Record<string, unknown>>) || [];
        for (let i = 0; i < items.length; i++) {
          const item = items[i];
          const lineNo = i + 1;
          const productId = item.productId || item.product_id ? String(item.productId || item.product_id) : null;
          const name = String(item.name || '');
          const qty = Math.floor(Number(item.qty));
          const price = round2(item.price);

          await manager.query(
            `INSERT INTO quote_items (tenant_id, quote_id, line_no, product_id, name, qty, price)
             VALUES ($1, $2, $3, $4, $5, $6, $7)
             ON CONFLICT (tenant_id, quote_id, line_no) DO NOTHING`,
            [tenantId, id, lineNo, productId, name, qty, price],
          );
        }
      }

      // 3.11 Movements
      const movements = snapshot.sa_movements || [];
      for (const m of movements) {
        const id = String(m.id);
        // Non-null: a movement with no product id at all is in `missingRefs`, refused above.
        const productId = fieldId(m, 'productId', 'product_id')!;
        const partNo = String(m.partNo || m.part_no || '');
        const name = String(m.name || '');
        const delta = Math.floor(Number(m.delta ?? 0));
        const type = String(m.type || 'adjustment-in');
        const note = m.note ? String(m.note) : null;
        const stockAfter = Math.floor(Number(m.stockAfter ?? m.stock_after ?? 0));
        const refId = m.refId || m.ref_id ? String(m.refId || m.ref_id) : null;
        const date = parseDate(m.date);

        await manager.query(
          `INSERT INTO movements (tenant_id, id, product_id, part_no, name, delta, type, note, stock_after, ref_id, date)
           VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11)
           ON CONFLICT (tenant_id, id) DO NOTHING`,
          [tenantId, id, productId, partNo, name, delta, type, note, stockAfter, refId, date],
        );
      }

      // 3.12 Shifts & nested drawer entries: sa_cash_drawer (the active shift) + sa_shift_history.
      // Each keeps the file's own id: `planBadIds` already refused a shift without a UUID one
      // (#616), so only this server's exports (BackupProcessor) get this far.
      //
      // 🔴 Every imported shift is archived (`is_active = false`), the file's drawer included.
      // An active drawer belongs to a device (`device_id`), and every close/entry/archive path
      // filters by it, so an active row whose device this shop does not have could never be
      // closed: `GET /shifts/current` (tenant-wide) showed it until a device opened a drawer,
      // then it and that day's entries fell out of both current and history for good. The
      // file's drawer is archived the way `openShift` archives yesterday's: auto-archived when
      // it was never closed, stamped now.
      for (const { sh, fromDrawer } of shifts) {
        const openedAt = parseDate(sh.openedAt || sh.opened_at);
        const dateStr = String(sh.date || sh.dateStr || sh.date_str || openedAt.toISOString().slice(0, 10));
        const shiftId = String(sh.id);
        const startingCash = round2(sh.startingCash || sh.starting_cash);
        const closedAt = sh.closedAt || sh.closed_at ? parseDate(sh.closedAt || sh.closed_at) : null;
        const physicalCash = sh.physicalCash != null || sh.physical_cash != null ? round2(sh.physicalCash ?? sh.physical_cash) : null;
        const autoArchived = fromDrawer ? closedAt == null : Boolean(sh.autoArchived ?? sh.auto_archived);
        const archivedAt = sh.archivedAt || sh.archived_at ? parseDate(sh.archivedAt || sh.archived_at) : null;

        await manager.query(
          `INSERT INTO shifts (tenant_id, id, date_str, starting_cash, opened_at, closed_at, physical_cash, is_active, auto_archived, archived_at, opened_by, device_id)
           VALUES ($1, $2, $3, $4, $5, $6, $7, FALSE, $8, CASE WHEN $9 THEN clock_timestamp() ELSE $10::timestamptz END, $11, $12)
           ON CONFLICT (tenant_id, id) DO NOTHING`,
          [
            tenantId, shiftId, dateStr, startingCash, openedAt, closedAt, physicalCash, autoArchived, fromDrawer, archivedAt,
            known(userIds, sh, 'openedBy', 'opened_by'), known(deviceIds, sh, 'deviceId', 'device_id'),
          ],
        );

        const entries = (sh.entries as Array<Record<string, unknown>>) || [];
        for (let j = 0; j < entries.length; j++) {
          const entry = entries[j];
          const entryId = String(entry.id);
          const type = String(entry.type || 'in');
          const amount = round2(entry.amount);
          // exportSnapshot() writes `note ?? ''`: an empty note stays empty, only absent is null.
          const note = entry.note != null ? String(entry.note) : null;
          const createdAt = parseDate(entry.createdAt || entry.created_at);

          await manager.query(
            `INSERT INTO drawer_entries (tenant_id, id, shift_id, type, amount, note, created_at, created_by)
             VALUES ($1, $2, $3, $4, $5, $6, $7, $8)
             ON CONFLICT (tenant_id, id) DO NOTHING`,
            [tenantId, entryId, shiftId, type, amount, note, createdAt, known(userIds, entry, 'createdBy', 'created_by')],
          );
        }
      }

      // 3.13 Parked Sales (sa_parked: each element is the cart blob, carrying id + parkedAt)
      const parked = snapshot.sa_parked || [];
      for (let i = 0; i < parked.length; i++) {
        const ps = parked[i];
        const id = String(ps.id);
        const parkedAt = parseDate(ps.parkedAt || ps.parked_at);
        const payload = ps.payload ? (typeof ps.payload === 'string' ? JSON.parse(ps.payload) : ps.payload) : ps;

        await manager.query(
          `INSERT INTO parked_sales (tenant_id, id, parked_at, payload)
           VALUES ($1, $2, $3, $4)
           ON CONFLICT (tenant_id, id) DO NOTHING`,
          [tenantId, id, parkedAt, JSON.stringify(payload)],
        );
      }

      // 3.14 Settings
      if (snapshot.sa_settings) {
        const set = snapshot.sa_settings;
        const shopName = String(set.shopName || set.shop_name || 'ร้านอะไหล่');
        const shopNameEn = String(set.shopNameEN || set.shop_name_en || '');
        const taxRate = round2(set.taxRate ?? set.tax_rate ?? 7);
        const quoteValidDays = Math.floor(Number(set.quoteValidDays ?? set.quote_valid_days ?? 30));
        const address = set.address ? String(set.address) : null;
        const phone = set.phone ? String(set.phone) : null;
        const cashierName = set.cashierName || set.cashier_name ? String(set.cashierName || set.cashier_name) : null;
        const taxId = set.taxId || set.tax_id ? String(set.taxId || set.tax_id) : null;
        const branchNo = set.branchNo || set.branch_no ? String(set.branchNo || set.branch_no) : null;

        await manager.query(
          `INSERT INTO settings (tenant_id, shop_name, shop_name_en, tax_rate, quote_valid_days, address, phone, cashier_name, tax_id, branch_no)
           VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10)
           ON CONFLICT (tenant_id) DO UPDATE SET
             shop_name = EXCLUDED.shop_name,
             shop_name_en = EXCLUDED.shop_name_en,
             tax_rate = EXCLUDED.tax_rate,
             quote_valid_days = EXCLUDED.quote_valid_days,
             address = EXCLUDED.address,
             phone = EXCLUDED.phone,
             cashier_name = EXCLUDED.cashier_name,
             tax_id = EXCLUDED.tax_id,
             branch_no = EXCLUDED.branch_no`,
          [tenantId, shopName, shopNameEn, taxRate, quoteValidDays, address, phone, cashierName, taxId, branchNo],
        );
      }

      // 3.15 Document counters: an imported `RC01-2569-10-0042` must raise device 01's
      // counter, or the server's next RC in that period is `…-0001` again and collides with
      // `UNIQUE (tenant_id, receipt_no)`. Numbers not in this server's format (the old app's
      // `RC90003021E869`) cannot collide and are skipped.
      const counters = await this.seedDocCounters(manager, tenantId, snapshot);
      result.docCounters = counters.written;
      if (counters.skippedDeviceNos.length > 0) result.docCounterSkippedDevices = counters.skippedDeviceNos;

      // 3.7 Audit log inside the business transaction
      await this.auditService.log(manager, {
        tenantId,
        ...('userId' in requester
          ? { userId: requester.userId, action: 'backup.imported' }
          : { platformAdminId: requester.platformAdminId, action: 'platform.tenant.import' }),
        // #238: how many soft-deleted rows the import invented, per table.
        // #252: how many orphaned supplier rows it dropped instead.
        after: {
          tombstones: tombstoneCounts,
          droppedSuppliers,
          mode: result.mode,
          inserted: snapshotCounts(snapshot),
          ...(result.deleted ? { deleted: result.deleted } : {}),
          ...(result.preImportExport ? { preImportExport: result.preImportExport } : {}),
          docCounters: result.docCounters,
          ...(result.docCounterSkippedDevices ? { docCounterSkippedDevices: result.docCounterSkippedDevices } : {}),
          ...(result.images ? { images: result.images } : {}),
        },
        ip,
      });

      // Last statement before COMMIT: re-stamp every row a device pulls by `updated_at`
      // (ADR-0010 keyset cursor, 30 s rewind). A row stamped at the start of a long import —
      // `now()` defaults on customers/mechanics, or an early product's clock_timestamp() —
      // commits later than its stamp and could land behind an already-advanced cursor (#217).
      for (const table of ['products', 'customers', 'mechanics'] as const) {
        await manager.query(`UPDATE ${table} SET updated_at = clock_timestamp() WHERE tenant_id = $1`, [tenantId]);
      }

      // #239 review (issue 2): the job's own success record, atomic with everything above —
      // see this method's doc comment. `status <> 'succeeded'` is a no-op guard, not a real
      // race: nothing else can reach this row while it is `queued`/`running`
      // (`uq_import_jobs_active`), so this only ever protects against calling `writeSnapshot`
      // twice for the same job, which `processJob` already avoids by returning early.
      if (jobId) {
        await manager.query(
          `UPDATE import_jobs
              SET status = 'succeeded', result = $2::jsonb, payload = NULL, error = NULL, finished_at = clock_timestamp()
            WHERE id = $1 AND status <> 'succeeded'`,
          [jobId, JSON.stringify(result)],
        );
      }
    });

    // #32: the transaction above has committed (it is the admin data source's own, not
    // a request transaction, so `invalidateAfterCommit` would not wait for it). A
    // throw inside it rejects before reaching this line, so a failed import
    // invalidates nothing.
    for (const ns of ['products', 'categories', 'customers', 'mechanics', 'settings'] as const) {
      await this.cache.invalidate(tenantId, ns);
    }

    return result;
  }

  /**
   * Pre-flight + write, synchronously, in one call — no job. `TenantImportController` never
   * calls this (it uses `createJob`/the worker's `processJob`, #239); it exists for callers
   * that seed a tenant directly, in-process, with no HTTP round trip and no need for async
   * semantics (`test/platform.spec.ts`'s mocked-DB suite, `test/cache-invalidation.e2e-spec.ts`,
   * `test/catalogue.e2e-spec.ts`). Same return shape the endpoint always answered before #239.
   */
  async importSnapshot(
    tenantId: string,
    snapshot: SnapshotPayload,
    adminId: string,
    ip?: string,
  ): Promise<{ status: 'success'; tenantId: string } & ImportJobResult> {
    const plan = await this.preflight(tenantId, snapshot);
    const result = await this.writeSnapshot(tenantId, snapshot, { platformAdminId: adminId }, ip, plan);
    return { status: 'success', tenantId, ...result };
  }

  /** Raises `doc_counters` to every imported number in this server's format. */
  private async seedDocCounters(
    manager: EntityManager,
    tenantId: string,
    snapshot: SnapshotPayload,
  ): Promise<{ written: number; skippedDeviceNos: number[] }> {
    const series: Array<[DocType, Array<Record<string, unknown>> | undefined, string, string]> = [
      ['receipt', snapshot.sa_sales, 'receiptNo', 'receipt_no'],
      ['cn', snapshot.sa_returns, 'cnNo', 'cn_no'],
      ['po', snapshot.sa_pos, 'poNo', 'po_no'],
      ['quote', snapshot.sa_quotes, 'quoteNo', 'quote_no'],
      ['cp', snapshot.sa_credit_payments, 'receiptNo', 'receipt_no'],
    ];
    const devices = (await manager.query(`SELECT id, device_no FROM devices WHERE tenant_id = $1`, [tenantId])) as Array<{
      id: string;
      device_no: number;
    }>;
    const deviceByNo = new Map(devices.map((d) => [Number(d.device_no), d.id]));
    const high = new Map<string, { deviceId: string; docType: DocType; period: string; seq: number }>();
    const skipped = new Set<number>();
    for (const [docType, rows, field, snake] of series) {
      for (const r of rows || []) {
        const m = DOC_NUMBER_REGEX.exec(String(r[field] ?? r[snake] ?? '').trim());
        if (!m || m[1] !== DOC_PREFIX[docType]) continue;
        // A device number this shop does not have: no device issues into it.
        const deviceId = deviceByNo.get(Number(m[2]));
        if (!deviceId) {
          skipped.add(Number(m[2]));
          continue;
        }
        const key = `${deviceId}|${docType}|${m[3]}`;
        const seq = Number(m[4]);
        if ((high.get(key)?.seq ?? 0) < seq) high.set(key, { deviceId, docType, period: m[3], seq });
      }
    }
    for (const c of high.values()) {
      await manager.query(
        `INSERT INTO doc_counters (tenant_id, device_id, doc_type, period, last_no)
         VALUES ($1, $2, $3, $4, $5)
         ON CONFLICT (tenant_id, device_id, doc_type, period)
         DO UPDATE SET last_no = GREATEST(doc_counters.last_no, EXCLUDED.last_no)`,
        [tenantId, c.deviceId, c.docType, c.period, c.seq],
      );
    }
    return { written: high.size, skippedDeviceNos: [...skipped].sort((a, b) => a - b) };
  }

  // ── #239: the import is a background job (owner decision, 2026-09-15) ──────────────────
  // A synchronous request took ~6.4 s per 2 MiB locally, and nginx's `proxy_read_timeout 30s`
  // can cut a bigger file off mid-flight while the transaction goes on to commit — the retry
  // then reads the tenant as already imported (409) with no job id to check. `POST .../import`
  // now runs pre-flight synchronously (fast: no write, one existence SELECT) so a bad file
  // still gets an immediate 400/409, then hands the write to a worker and answers 202.

  /**
   * `POST /platform/tenants/:id/import` — pre-flight, then enqueue. Never writes itself.
   * `zipFile`: the uploaded backup ZIP (`zip-upload.ts`) — its data.json replaces `snapshot`;
   * the file is moved to the job or, on any refusal, deleted.
   */
  async createJob(
    tenantId: string,
    snapshot: SnapshotPayload,
    adminId: string,
    ip: string | undefined,
    zipFile?: string,
  ): Promise<{ jobId: string }> {
    return this.withUpload(zipFile, () =>
      this.enqueue(tenantId, snapshot, { platformAdminId: adminId }, ip, false, undefined, zipFile),
    );
  }

  /** An uploaded ZIP a controller refused before handing it over. */
  async discardUpload(zipFile: string | undefined): Promise<void> {
    if (zipFile) await rm(zipFile, { force: true });
  }

  /** Runs `fn`; if it throws, the uploaded ZIP (if any, and not yet moved to its job) goes. */
  private async withUpload<T>(zipFile: string | undefined, fn: () => Promise<T>): Promise<T> {
    try {
      return await fn();
    } catch (err) {
      if (zipFile) await rm(zipFile, { force: true });
      throw err;
    }
  }

  /**
   * `POST /backup/import` — the shop owner importing into their own shop. Same pre-flight,
   * same one-job-at-a-time index, same worker: only the requester differs. `tenantId` is
   * the one `TenantGuard` authorised, never one the request names.
   */
  async createOwnerJob(
    tenantId: string,
    snapshot: SnapshotPayload,
    userId: string,
    ip: string | undefined,
    replace?: { confirmShopName: string },
    jobId?: string,
    zipFile?: string,
  ): Promise<{ jobId: string }> {
    return this.withUpload(zipFile, () =>
      this.createOwnerJobFrom(tenantId, snapshot, userId, ip, replace, jobId, zipFile),
    );
  }

  private async createOwnerJobFrom(
    tenantId: string,
    snapshot: SnapshotPayload,
    userId: string,
    ip: string | undefined,
    replace: { confirmShopName: string } | undefined,
    jobId: string | undefined,
    zipFile: string | undefined,
  ): Promise<{ jobId: string }> {
    if (replace) {
      assertValidTenantId(tenantId);
      // The owner typed the shop's name — the one on their screen, `settings.shop_name`.
      const rows = (await this.adminDs.query(
        `SELECT COALESCE(s.shop_name, t.shop_name) AS shop_name
           FROM tenants t LEFT JOIN settings s ON s.tenant_id = t.id
          WHERE t.id = $1`,
        [tenantId],
      )) as Array<{ shop_name: string }>;
      if (rows.length === 0 || normaliseShopName(rows[0].shop_name) !== normaliseShopName(replace.confirmShopName)) {
        throw new BadRequestException({
          code: 'CONFIRM_SHOP_NAME_MISMATCH',
          message: 'confirmShopName does not match this shop name — replace refused',
        });
      }
    }
    return this.enqueue(tenantId, snapshot, { userId }, ip, Boolean(replace), jobId, zipFile);
  }

  private async enqueue(
    tenantId: string,
    snapshot: SnapshotPayload,
    requester: ImportRequester,
    ip: string | undefined,
    replace = false,
    requestedJobId?: string,
    zipFile?: string,
  ): Promise<{ jobId: string }> {
    assertValidTenantId(tenantId);
    if (zipFile) {
      // Structure checked and data.json parsed here, so a bad ZIP is a 400 before any job
      // exists; its images are only inflated by the worker.
      snapshot = (await inspectSnapshotZip(zipFile)).snapshot as SnapshotPayload;
    }
    await this.preflight(tenantId, snapshot, replace);

    // The owner's client names its job (a UUID it minted) so that, when the upload's reply is
    // lost, it can still find the job by polling it instead of sending the file again.
    const jobId = requestedJobId ?? newUuid();
    try {
      await this.adminDs.transaction(async (manager) => {
        // #239 review (issue 1): a worker that crashed or stalled leaves its row 'queued' or
        // 'running' forever — nothing else ever transitions it — and `uq_import_jobs_active`
        // then refuses every later import for this tenant. Reclaim only a row this stale
        // (`STALE_JOB_CEILING_MINUTES`'s doc comment has the worst-case-time math); a genuinely
        // in-flight job's timestamp is recent and survives this UPDATE untouched, so a real
        // concurrent attempt still hits the unique index below and gets 409, same as today.
        // `COALESCE(started_at, created_at)`: a `queued` job that a worker never even picked
        // up has no `started_at` yet.
        await manager.query(
          `UPDATE import_jobs
              SET status = 'failed', error = 'stale: worker lost', payload = NULL, finished_at = clock_timestamp()
            WHERE tenant_id = $1
              AND status IN ('queued', 'running')
              AND COALESCE(started_at, created_at) < now() - ($2 || ' minutes')::interval`,
          [tenantId, STALE_JOB_CEILING_MINUTES],
        );
        await manager.query(
          `INSERT INTO import_jobs (tenant_id, id, status, payload, requested_by, ip)
           VALUES ($1, $2, 'queued', $3::jsonb, $4, $5)`,
          [tenantId, jobId, JSON.stringify(snapshot), ('platformAdminId' in requester && requester.platformAdminId) || null, ip ?? null],
        );
      });
    } catch (err) {
      if (isUniqueViolationOn(err, 'import_jobs_pkey')) {
        throw new ConflictException({ code: 'IMPORT_JOB_EXISTS', message: `Import job '${jobId}' already exists` });
      }
      if (isUniqueViolationOn(err, 'uq_import_jobs_active')) {
        throw new ConflictException({
          code: 'IMPORT_IN_PROGRESS',
          message: 'An import is already queued or running for this tenant',
        });
      }
      throw err;
    }

    // Before the job is queued: the worker reads the images from here.
    const dest = zipFile ? importZipPath(tenantId, jobId) : undefined;
    if (zipFile && dest) {
      await mkdir(dirname(dest), { recursive: true });
      await rename(zipFile, dest);
    }

    const payload: TenantImportJobPayload = {
      tenantId,
      correlationId: newUuid(),
      importJobId: jobId,
      ...('userId' in requester ? { requestedByUserId: requester.userId } : {}),
      ...(replace ? { replace: true } : {}),
      ...(zipFile ? { zip: true } : {}),
    };
    try {
      await this.importQueue.add(JOB_TENANT_IMPORT, payload, DEFAULT_JOB_OPTIONS);
    } catch (err) {
      // No worker will ever read the moved ZIP, and `withUpload` only knows its old path.
      if (dest) await rm(dest, { force: true });
      throw err;
    }
    return { jobId };
  }

  /**
   * `GET /platform/tenants/:id/import/:jobId` and `GET /backup/import/:jobId` — the job row is
   * the single source of truth.
   */
  async getJob(tenantId: string, jobId: string): Promise<ImportJobStatus> {
    assertValidTenantId(tenantId);
    const rows = await this.adminDs.query(
      `SELECT id, status, result, error FROM import_jobs WHERE tenant_id = $1 AND id = $2`,
      [tenantId, jobId],
    );
    if (rows.length === 0) {
      throw new NotFoundException(`Import job '${jobId}' not found for this tenant`);
    }
    const row = rows[0] as { id: string; status: ImportJobState; result: ImportJobResult | null; error: string | null };
    return {
      jobId: row.id,
      status: row.status,
      ...(row.result ? { tombstones: row.result.tombstones, droppedSuppliers: row.result.droppedSuppliers } : {}),
      ...(row.result?.docCounterSkippedDevices ? { docCounterSkippedDevices: row.result.docCounterSkippedDevices } : {}),
      ...(row.result?.images ? { images: row.result.images } : {}),
      ...(row.error ? { error: row.error } : {}),
    };
  }

  // ── Worker side (`TenantImportProcessor`) — BullMQ concerns stay in the processor ──────

  async markRunning(jobId: string): Promise<void> {
    await this.adminDs.query(`UPDATE import_jobs SET status = 'running', started_at = clock_timestamp() WHERE id = $1`, [jobId]);
  }

  /** On the LAST attempt only, per BullMQ convention (`TenantJobRunner.routeToDlq`'s rule). */
  async markFailed(jobId: string, error: string, final: boolean): Promise<void> {
    if (final) {
      await this.adminDs.query(
        `UPDATE import_jobs SET status = 'failed', error = $2, payload = NULL, finished_at = clock_timestamp() WHERE id = $1`,
        [jobId, error],
      );
    } else {
      // A retry still has to read `payload` back, so it is kept — only the last attempt's
      // message is recorded, in case every attempt fails and the row is inspected later.
      await this.adminDs.query(`UPDATE import_jobs SET error = $2 WHERE id = $1`, [jobId, error]);
    }
  }

  /**
   * The worker's entry point: load, validate again (defence in depth), write, report.
   * `writeSnapshot` (given `jobId`) writes `status = 'succeeded'` itself, atomically with the
   * business data (#239 review, issue 2) — there is no separate `markSucceeded` step, and so
   * no gap between "the import committed" and "the row says so" for a crash to land in.
   */
  async processJob(jobId: string, requestedByUserId?: string, replace = false, zip = false): Promise<ImportJobResult> {
    const rows = await this.adminDs.query(
      `SELECT tenant_id, payload, requested_by, ip, status, result FROM import_jobs WHERE id = $1`,
      [jobId],
    );
    if (rows.length === 0) {
      throw new Error(`import job '${jobId}' not found`);
    }
    const row = rows[0] as {
      tenant_id: string;
      payload: SnapshotPayload | null;
      requested_by: string | null;
      ip: string | null;
      status: ImportJobState;
      result: ImportJobResult | null;
    };
    if (row.status === 'succeeded') {
      // A retry landing here means the import itself already committed (§ above) and only
      // the *acknowledgement* — this call returning, the BullMQ job completing — was lost, so
      // re-running would import everything a second time against data that is already there.
      // The transaction that wrote the data already recorded success in the same commit; this
      // is that recorded result, not a re-derivation.
      if (zip) await this.removeImportZip(row.tenant_id, jobId);
      return row.result as ImportJobResult;
    }
    if (!row.payload) {
      // Not succeeded, and no payload left: a prior attempt's *final* failure already ran
      // (`markFailed` clears payload only when `final`), so retrying would preflight/write
      // against nothing.
      throw new Error(`import job '${jobId}' has no payload left to process (already finished)`);
    }
    const plan = await this.preflight(row.tenant_id, row.payload, replace);
    const requester: ImportRequester = requestedByUserId
      ? { userId: requestedByUserId }
      : { platformAdminId: row.requested_by ?? '' };
    // Files older than this that no product references once the import commits are the
    // replaced data's (or a crashed attempt's) — the sweep below removes them.
    const startedAt = Date.now();
    const images = zip ? await this.importImages(row.tenant_id, jobId, row.payload) : undefined;
    let result: ImportJobResult;
    try {
      result = await this.writeSnapshot(
        row.tenant_id, row.payload, requester, row.ip ?? undefined, plan, jobId, replace, images,
      );
    } catch (err) {
      // Never committed: this attempt's images are orphans unless another product names them.
      if (images) await this.dropUnreferencedImages(row.tenant_id, [...new Set(images.keys.values())]);
      throw err;
    }
    await this.sweepOrphanImages(row.tenant_id, startedAt);
    if (zip) await this.removeImportZip(row.tenant_id, jobId);
    return result;
  }

  /**
   * Every image the snapshot's products name, read from the job's ZIP one at a time and put
   * through the same sharp pipeline as an upload: re-encoded (thumbnail regenerated), key
   * recomputed, both files written. Runs before the import transaction, so the transaction
   * holds nothing across sharp. An image sharp refuses is counted and skipped (that product
   * imports with no image); a ZIP that is itself broken fails the job.
   */
  private async importImages(tenantId: string, jobId: string, snapshot: SnapshotPayload): Promise<ImportedImages> {
    const wanted = snapshotImageKeys(snapshot);
    const keys = new Map<string, string>();
    let rejected = 0;
    await forEachZipImage(importZipPath(tenantId, jobId), wanted, async (fileKey, bytes) => {
      let image;
      try {
        image = await processProductImage(bytes);
      } catch (err) {
        if (err instanceof HttpException) {
          rejected++;
          return;
        }
        throw err;
      }
      await productImages.writeImageFiles(tenantId, image.key, image, false);
      keys.set(fileKey, image.key);
    });
    // Before the transaction that names them commits.
    if (keys.size > 0) await flushImageFiles();
    return { keys, counts: { imported: keys.size, missing: wanted.length - keys.size - rejected, rejected } };
  }

  /** `keys` whose files no product of the tenant references any more are removed. */
  private async dropUnreferencedImages(tenantId: string, keys: string[]): Promise<void> {
    if (keys.length === 0) return;
    try {
      const rows = (await this.adminDs.query(
        `SELECT DISTINCT image_key FROM products WHERE tenant_id = $1 AND image_key = ANY($2::text[])`,
        [tenantId, keys],
      )) as Array<{ image_key: string }>;
      const referenced = new Set(rows.map((r) => r.image_key));
      for (const key of keys) if (!referenced.has(key)) await productImages.removeImageFiles(tenantId, key);
    } catch (err) {
      this.logger?.warn({ err, tenantId }, 'import: removing unreferenced product images failed');
    }
  }

  /**
   * After the import commits: every image file of the tenant that no product references and
   * that predates this job is removed — a replace import's old images, or a crashed attempt's.
   * The mtime bound spares a file a concurrent `PUT /products/:id/image` has just written but
   * not yet committed. Best effort, logged. 🔴 Bound to the `product-images` store by name: the
   * `sale-photos` volume (10_SALE_PHOTO_EVIDENCE.md §0 C) survives every import, rows and files.
   */
  private async sweepOrphanImages(tenantId: string, before: number): Promise<void> {
    try {
      const rows = (await this.adminDs.query(
        `SELECT DISTINCT image_key FROM products WHERE tenant_id = $1 AND image_key IS NOT NULL`,
        [tenantId],
      )) as Array<{ image_key: string }>;
      const referenced = new Set(rows.map((r) => r.image_key));
      for (const [key, mtimeMs] of await productImages.listImageKeys(tenantId)) {
        if (!referenced.has(key) && mtimeMs < before) await productImages.removeImageFiles(tenantId, key);
      }
    } catch (err) {
      this.logger?.warn({ err, tenantId }, 'import: orphan product image sweep failed');
    }
  }

  /** The job's uploaded ZIP, once the job has succeeded or failed for good. Best effort. */
  async removeImportZip(tenantId: string, jobId: string): Promise<void> {
    try {
      await rm(importZipPath(tenantId, jobId), { force: true });
    } catch (err) {
      this.logger?.warn({ err, tenantId, jobId }, 'import: removing the uploaded ZIP failed');
    }
  }
}
