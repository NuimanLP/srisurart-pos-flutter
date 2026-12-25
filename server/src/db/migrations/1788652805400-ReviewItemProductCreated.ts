import type { MigrationInterface, QueryRunner } from 'typeorm';

/**
 * UX overhaul stage B: a ninth review kind, `product_created` — a product added by a user who
 * is not the owner. The product is sellable at once; the item asks the owner to check it.
 *
 * Only widens the CHECK, so the previous release keeps working against this schema (it never
 * writes the kind, and lists whatever is stored); a code rollback needs no `down`. No unique
 * index: the server mints the product id in the same transaction, so a second item for the
 * same product cannot arise.
 */
export class ReviewItemProductCreated1788652805400 implements MigrationInterface {
  name = 'ReviewItemProductCreated1788652805400';

  async up(q: QueryRunner): Promise<void> {
    await q.query(`ALTER TABLE owner_review_items DROP CONSTRAINT ck_owner_review_items_kind`);
    await q.query(`
      ALTER TABLE owner_review_items
        ADD CONSTRAINT ck_owner_review_items_kind CHECK (kind IN (
          'void_offline',
          'credit_override',
          'shift_uncounted',
          'date_flag',
          'device_force_retired',
          'receipt_renumbered',
          'quote_conflict',
          'drawer_overdrawn_offline',
          'product_created'
        ))`);
  }

  async down(q: QueryRunner): Promise<void> {
    // The 8-kind CHECK cannot be restored over rows of the ninth kind.
    await q.query(`DELETE FROM owner_review_items WHERE kind = 'product_created'`);
    await q.query(`ALTER TABLE owner_review_items DROP CONSTRAINT ck_owner_review_items_kind`);
    await q.query(`
      ALTER TABLE owner_review_items
        ADD CONSTRAINT ck_owner_review_items_kind CHECK (kind IN (
          'void_offline',
          'credit_override',
          'shift_uncounted',
          'date_flag',
          'device_force_retired',
          'receipt_renumbered',
          'quote_conflict',
          'drawer_overdrawn_offline'
        ))`);
  }
}
