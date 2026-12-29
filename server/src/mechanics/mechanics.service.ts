import { HttpException, HttpStatus, Injectable } from '@nestjs/common';
import type { EntityManager } from 'typeorm';
import { AuditService, type WriteActor } from '../audit/audit.service.js';
import { newUuid } from '../common/ids.js';
import { currentRequestContext } from '../common/request-context.js';
import { TenantService } from '../common/database/tenant.service.js';
import { TenantCache } from '../infra/tenant-cache.service.js';
import { returning } from '../common/sql.js';
import type { SaleWithItems } from '../sales/sale-reads.service.js';
import { SaleReadsService } from '../sales/sale-reads.service.js';
import type { MechanicCreate, MechanicPatch } from '../people/people.dto.js';

export interface Mechanic {
  id: string;
  code: string;
  name: string;
  nameTH: string | null;
  nickname: string | null;
  shopName: string | null;
  phone: string | null;
  note: string | null;
  creditLimit: string;
  creditBalance: string;
  totalSales: string;
  totalCredit: string;
  totalDiscount: string;
  totalMarkup: string;
  createdAt: string;
  updatedAt: string;
  deletedAt: string | null;
}

interface MechanicRow {
  id: string;
  code: string;
  name: string;
  name_th: string | null;
  nickname: string | null;
  shop_name: string | null;
  phone: string | null;
  note: string | null;
  credit_limit: string;
  credit_balance: string;
  total_sales: string;
  total_credit: string;
  total_discount: string;
  total_markup: string;
  created_at: Date;
  updated_at: Date;
  deleted_at: Date | null;
}

const COLUMNS = `id, code, name, name_th, nickname, shop_name, phone, note,
                 credit_limit, credit_balance, total_sales, total_credit,
                 total_discount, total_markup, created_at, updated_at, deleted_at`;

const CURSOR_TIMESTAMP = `to_char(updated_at AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"')`;

@Injectable()
export class MechanicsService {
  constructor(
    private readonly saleReads: SaleReadsService,
    private readonly cache: TenantCache,
    private readonly tenants: TenantService,
    private readonly audit: AuditService,
  ) {}

  list(query: {
    search?: string;
    updatedSince?: string;
    afterId?: string;
    page: number;
    limit: number;
  }): Promise<{
    items: Mechanic[];
    total?: number;
    nextCursor?: { updatedSince: string; afterId: string } | null;
    fromCache: boolean;
  }> {
    return this.tenants.runTx(() => this.listIn(query));
  }

  private async listIn(query: {
    search?: string;
    updatedSince?: string;
    afterId?: string;
    page: number;
    limit: number;
  }): Promise<{
    items: Mechanic[];
    total?: number;
    nextCursor?: { updatedSince: string; afterId: string } | null;
    fromCache: boolean;
  }> {
    const { tenantId, manager } = currentRequestContext();
    // #32: cache-aside on `t:{tid}:mechanics:g:{token}:list:…`. The prefix is taken
    // before the query — see `TenantCache.prefix` for why that order matters.
    const prefix = await this.cache.prefix(tenantId, 'mechanics');
    const key =
      prefix === null || query.updatedSince
        ? null
        : `${prefix}list:` +
          (query.search ? `s:${encodeURIComponent(query.search)}:` : '') +
          `${query.page}:${query.limit}`;
    if (key !== null) {
      const cached = await this.cache.get<{
        items: Mechanic[];
        total: number;
        nextCursor?: { updatedSince: string; afterId: string } | null;
      }>(key);
      if (cached) return { ...cached, fromCache: true };
    }
    const params: unknown[] = [tenantId];
    const where = [
      'tenant_id = $1::uuid',
      query.updatedSince ? 'TRUE' : 'deleted_at IS NULL',
    ];
    if (query.search) {
      params.push(`%${escapeLike(query.search)}%`);
      where.push(
        `(code ILIKE $${params.length} ESCAPE '\\' OR name ILIKE $${params.length} ESCAPE '\\' OR COALESCE(name_th, '') ILIKE $${params.length} ESCAPE '\\' OR COALESCE(nickname, '') ILIKE $${params.length} ESCAPE '\\' OR COALESCE(shop_name, '') ILIKE $${params.length} ESCAPE '\\' OR COALESCE(phone, '') ILIKE $${params.length} ESCAPE '\\')`,
      );
    }
    if (query.updatedSince && query.afterId) {
      params.push(query.updatedSince, query.afterId);
      where.push(
        `(updated_at, id) > ($${params.length - 1}::timestamptz, $${params.length})`,
      );
    } else if (query.updatedSince) {
      params.push(query.updatedSince);
      where.push(`updated_at > $${params.length}::timestamptz`);
    }
    const order = query.updatedSince
      ? 'updated_at ASC, id ASC'
      : 'updated_at DESC, id DESC';
    const clause = where.join(' AND ');
    // #417: no count on a keyset sync read — see ProductsService.listUncachedIn.
    const total = query.updatedSince
      ? undefined
      : (
          (await manager.query(
            `SELECT count(*)::int AS n FROM mechanics WHERE ${clause}`,
            params,
          )) as { n: number }[]
        )[0].n;
    params.push(query.limit, (query.page - 1) * query.limit);
    const rows = (await manager.query(
      `SELECT ${COLUMNS}, ${CURSOR_TIMESTAMP} AS updated_at_cursor FROM mechanics
        WHERE ${clause}
        ORDER BY ${order}
        LIMIT $${params.length - 1} OFFSET $${params.length}`,
      params,
    )) as (MechanicRow & { updated_at_cursor: string })[];
    const items = rows.map(toMechanic);
    const last = rows[rows.length - 1];
    const nextCursor = query.updatedSince
      ? last
        ? { updatedSince: last.updated_at_cursor, afterId: last.id }
        : null
      : undefined;
    const page = { items, total, nextCursor };
    if (key !== null) await this.cache.set(key, page, 'mechanics');
    return { ...page, fromCache: false };
  }

  byId(id: string): Promise<Mechanic> {
    return this.tenants.runTx(() => this.byIdIn(id));
  }

  private async byIdIn(id: string): Promise<Mechanic> {
    const { tenantId, manager } = currentRequestContext();
    const rows = (await manager.query(
      `SELECT ${COLUMNS} FROM mechanics
        WHERE tenant_id = $1::uuid AND id = $2 AND deleted_at IS NULL`,
      [tenantId, id],
    )) as MechanicRow[];
    if (rows.length === 0) throw mechanicNotFound();
    return toMechanic(rows[0]);
  }

  create(input: MechanicCreate, actor: WriteActor): Promise<Mechanic> {
    return this.tenants.runTx(() => this.createIn(input, actor));
  }

  private async createIn(input: MechanicCreate, actor: WriteActor): Promise<Mechanic> {
    const { tenantId, manager } = currentRequestContext();
    await manager.query(
      `SELECT pg_advisory_xact_lock(hashtextextended($1, 0))`,
      [`${tenantId}:mechanics:code`],
    );
    const maxRows = (await manager.query(
      `SELECT COALESCE(MAX((substring(code FROM '^M([0-9]+)$'))::int), 0)::int AS n
         FROM mechanics
        WHERE tenant_id = $1::uuid AND code ~ '^M[0-9]+$'`,
      [tenantId],
    )) as { n: number }[];
    const code = `M${String(maxRows[0].n + 1).padStart(3, '0')}`;
    const rows = (await manager.query(
      `INSERT INTO mechanics
              (tenant_id, id, code, name, name_th, nickname, shop_name, phone, note, credit_limit)
            VALUES ($1::uuid, $2, $3, $4, $5, $6, $7, $8, $9, $10)
         RETURNING ${COLUMNS}`,
      [
        tenantId,
        newUuid(),
        code,
        input.name,
        input.nameTH,
        input.nickname,
        input.shopName,
        input.phone,
        input.note,
        input.creditLimit,
      ],
    )) as MechanicRow[];
    if (Number(rows[0].credit_limit) > 0) {
      await this.auditCreditLimit(manager, tenantId, actor, rows[0].id, null, rows[0].credit_limit);
    }
    this.cache.invalidateAfterCommit(tenantId, 'mechanics');
    return toMechanic(rows[0]);
  }

  update(id: string, patch: MechanicPatch, actor: WriteActor): Promise<Mechanic> {
    return this.tenants.runTx(() => this.updateIn(id, patch, actor));
  }

  private async updateIn(id: string, patch: MechanicPatch, actor: WriteActor): Promise<Mechanic> {
    const { tenantId, manager } = currentRequestContext();
    const values: unknown[] = [tenantId, id];
    const columns: Record<string, string> = {
      name: 'name',
      nameTH: 'name_th',
      nickname: 'nickname',
      shopName: 'shop_name',
      phone: 'phone',
      note: 'note',
      creditLimit: 'credit_limit',
    };
    const sets: string[] = [];
    for (const [field, value] of Object.entries(patch)) {
      values.push(value);
      sets.push(`${columns[field]} = $${values.length}`);
    }
    sets.push('updated_at = clock_timestamp()');
    // The old limit comes back from the same statement, under the lock the UPDATE takes anyway.
    const rows = returning<MechanicRow & { old_limit: string }>(
      await manager.query(
        `UPDATE mechanics SET ${sets.join(', ')}
           FROM (SELECT id AS old_id, credit_limit AS old_limit
                   FROM mechanics
                  WHERE tenant_id = $1::uuid AND id = $2 AND deleted_at IS NULL
                    FOR NO KEY UPDATE) old
          WHERE tenant_id = $1::uuid AND id = old_id
      RETURNING ${COLUMNS}, old_limit`,
        values,
      ),
    );
    if (rows.length === 0) throw mechanicNotFound();
    const { old_limit, ...row } = rows[0];
    if (row.credit_limit !== old_limit) {
      await this.auditCreditLimit(manager, tenantId, actor, id, old_limit, row.credit_limit);
    }
    this.cache.invalidateAfterCommit(tenantId, 'mechanics');
    return toMechanic(row);
  }

  /** A raised limit is money lent without a sale, so it is logged with the old figure. */
  private auditCreditLimit(
    manager: EntityManager,
    tenantId: string,
    actor: WriteActor,
    id: string,
    before: string | null,
    after: string,
  ): Promise<void> {
    return this.audit.log(manager, {
      tenantId,
      userId: actor.userId,
      deviceId: actor.deviceId,
      action: 'mechanic.credit_limit',
      entity: 'mechanic',
      entityId: id,
      before: before === null ? undefined : { creditLimit: before },
      after: { creditLimit: after },
    });
  }

  delete(id: string, actor: WriteActor): Promise<{ id: string; deleted: true }> {
    return this.tenants.runTx(() => this.deleteIn(id, actor));
  }

  private async deleteIn(id: string, actor: WriteActor): Promise<{ id: string; deleted: true }> {
    const { tenantId, manager } = currentRequestContext();
    // Owner, 2026-10-03: a mechanic who still owes credit cannot be deleted —
    // the debt would vanish from the screen and its outstanding total. Lock the
    // row so a concurrent credit sale cannot slip in between check and delete.
    const locked = returning<{ credit_balance: string; deleted_at: Date | null }>(
      await manager.query(
        `SELECT credit_balance, deleted_at FROM mechanics
          WHERE tenant_id = $1::uuid AND id = $2
          FOR UPDATE`,
        [tenantId, id],
      ),
    );
    if (
      locked.length > 0 &&
      locked[0].deleted_at === null &&
      Number(locked[0].credit_balance) > 0
    ) {
      throw mechanicHasBalance(locked[0].credit_balance);
    }
    await manager.query(
      `UPDATE mechanics
          SET deleted_at = COALESCE(deleted_at, clock_timestamp()),
              updated_at = CASE WHEN deleted_at IS NULL THEN clock_timestamp() ELSE updated_at END
        WHERE tenant_id = $1::uuid AND id = $2`,
      [tenantId, id],
    );
    if (locked.length > 0 && locked[0].deleted_at === null) {
      await this.audit.log(manager, {
        tenantId,
        userId: actor.userId,
        deviceId: actor.deviceId,
        action: 'mechanic.delete',
        entity: 'mechanic',
        entityId: id,
      });
    }
    this.cache.invalidateAfterCommit(tenantId, 'mechanics');
    return { id, deleted: true };
  }

  sales(
    id: string,
    page: number,
    limit: number,
  ): Promise<{ items: SaleWithItems[]; total: number }> {
    return this.tenants.runTx(() => this.salesIn(id, page, limit));
  }

  private async salesIn(
    id: string,
    page: number,
    limit: number,
  ): Promise<{ items: SaleWithItems[]; total: number }> {
    await this.byId(id);
    return this.saleReads.list({ mechanicId: id, page, limit });
  }
}

function toMechanic(row: MechanicRow): Mechanic {
  return {
    id: row.id,
    code: row.code,
    name: row.name,
    nameTH: row.name_th,
    nickname: row.nickname,
    shopName: row.shop_name,
    phone: row.phone,
    note: row.note,
    creditLimit: row.credit_limit,
    creditBalance: row.credit_balance,
    totalSales: row.total_sales,
    totalCredit: row.total_credit,
    totalDiscount: row.total_discount,
    totalMarkup: row.total_markup,
    createdAt: row.created_at.toISOString(),
    updatedAt: row.updated_at.toISOString(),
    deletedAt: row.deleted_at?.toISOString() ?? null,
  };
}

function mechanicNotFound(): HttpException {
  return new HttpException(
    { code: 'MECHANIC_NOT_FOUND', message: 'Mechanic not found' },
    HttpStatus.NOT_FOUND,
  );
}

function escapeLike(value: string): string {
  return value.replace(/[\\%_]/g, (character) => `\\${character}`);
}

/** Owner, 2026-10-03: refuse deleting a mechanic who still owes money. */
function mechanicHasBalance(creditBalance: string): HttpException {
  return new HttpException(
    {
      code: 'MECHANIC_HAS_BALANCE',
      message: 'Mechanic still has an outstanding credit balance.',
      details: { creditBalance },
    },
    HttpStatus.CONFLICT,
  );
}
