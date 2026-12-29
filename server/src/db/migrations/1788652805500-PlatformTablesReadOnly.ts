import type { MigrationInterface, QueryRunner } from 'typeorm';
import { APP_ROLE } from './1788652800001-RowLevelSecurity.js';

/**
 * The app role could write the two tables that have no RLS: with one injected or buggy statement,
 * a request of any shop could suspend another shop (`tenants`) or add itself as a platform admin
 * (`platform_admins`), and could read that table's password hashes.
 *
 * No `pos_app` code path does either. Both tables are written, and `platform_admins` is read, only
 * over `ADMIN_DATA_SOURCE` and the bootstrap scripts, which connect as the owner. `tenants` stays
 * readable: `TenantGuard` reads the status there. Foreign keys to both are checked as the table
 * owner, so inserts that point at them keep working.
 */
export class PlatformTablesReadOnly1788652805500 implements MigrationInterface {
  name = 'PlatformTablesReadOnly1788652805500';

  async up(q: QueryRunner): Promise<void> {
    await q.query(`REVOKE INSERT, UPDATE, DELETE ON tenants FROM ${APP_ROLE}`);
    await q.query(`REVOKE ALL ON platform_admins FROM ${APP_ROLE}`);
  }

  async down(q: QueryRunner): Promise<void> {
    await q.query(`GRANT SELECT, INSERT, UPDATE, DELETE ON tenants, platform_admins TO ${APP_ROLE}`);
  }
}
