import type { MigrationInterface, QueryRunner } from 'typeorm';

/**
 * Money that does not add up cannot be stored, and a tenth review kind, `credit_not_deducted`.
 *
 * The rules are as wide as what the old app and every release wrote:
 *  - 0.02: an imported bill has its three figures rounded each for itself.
 *  - `GREATEST(0, …)`: taking a piece out of the cart after typing the discount left more discount
 *    than goods, and the old total stopped at 0. A return of such a bill went BELOW 0, so
 *    `returns` has the sum but no lower bound.
 * A credit bill without a mechanic is refused by the API only: the release before wrote them, and
 * a rollback must be able to. The CHECK for it can come one release later.
 *
 * The previous release never writes the new kind and lists whatever is stored, so a code rollback
 * needs no `down`.
 */
const KINDS = [
  'void_offline',
  'credit_override',
  'shift_uncounted',
  'date_flag',
  'device_force_retired',
  'receipt_renumbered',
  'quote_conflict',
  'drawer_overdrawn_offline',
  'product_created',
];
const kindCheck = (kinds: string[]) => `
  ALTER TABLE owner_review_items
    DROP CONSTRAINT ck_owner_review_items_kind,
    ADD CONSTRAINT ck_owner_review_items_kind CHECK (kind IN (${kinds.map((k) => `'${k}'`).join(', ')}))`;

export class BooksStayRight1788652806500 implements MigrationInterface {
  name = 'BooksStayRight1788652806500';

  async up(q: QueryRunner): Promise<void> {
    await q.query(`
      ALTER TABLE sales ADD CONSTRAINT ck_sales_money CHECK (
        subtotal >= 0 AND discount >= 0 AND total >= 0
        AND abs(GREATEST(0, subtotal - discount) - total) <= 0.02)`);
    await q.query(`
      ALTER TABLE returns ADD CONSTRAINT ck_returns_money CHECK (
        abs(refund_subtotal - refund_discount - refund_total) <= 0.02)`);
    await q.query(`ALTER TABLE sale_items ADD CONSTRAINT ck_sale_items_price CHECK (price >= 0)`);
    await q.query(`ALTER TABLE return_items ADD CONSTRAINT ck_return_items_price CHECK (price >= 0)`);
    await q.query(kindCheck([...KINDS, 'credit_not_deducted']));
  }

  async down(q: QueryRunner): Promise<void> {
    await q.query(`DELETE FROM owner_review_items WHERE kind = 'credit_not_deducted'`);
    await q.query(kindCheck(KINDS));
    await q.query(`ALTER TABLE return_items DROP CONSTRAINT ck_return_items_price`);
    await q.query(`ALTER TABLE sale_items DROP CONSTRAINT ck_sale_items_price`);
    await q.query(`ALTER TABLE returns DROP CONSTRAINT ck_returns_money`);
    await q.query(`ALTER TABLE sales DROP CONSTRAINT ck_sales_money`);
  }
}
