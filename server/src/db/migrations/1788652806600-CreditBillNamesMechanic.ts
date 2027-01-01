import type { MigrationInterface, QueryRunner } from 'typeorm';
import { APP_ROLE } from './1788652800001-RowLevelSecurity.js';

/**
 * The API never writes a credit bill that names no mechanic: nobody would owe the money
 * (`parseSaleParty` refuses it first; this is for the day another way in forgets to ask).
 *
 * A trigger and not the CHECK that `BooksStayRight` announced, because such bills may exist: the
 * releases before #906 took them. A CHECK, also a NOT VALID one, looks at a row again on every
 * UPDATE, so the void or the full return of such a bill would be refused. And it would refuse the
 * owner's own backup with such a bill in it. The import runs as the table owner, not as
 * `APP_ROLE`, and is let through; the nightly check still reports the bill (books-check, rule 17).
 *
 * No row is read or changed here, and the previous release never writes such a bill, so a code
 * rollback needs no `down`.
 */
export class CreditBillNamesMechanic1788652806600 implements MigrationInterface {
  name = 'CreditBillNamesMechanic1788652806600';

  async up(q: QueryRunner): Promise<void> {
    await q.query(`
      CREATE FUNCTION refuse_credit_bill_without_mechanic() RETURNS trigger LANGUAGE plpgsql AS $$
      BEGIN
        RAISE EXCEPTION 'credit bill % names no mechanic', NEW.id
          USING ERRCODE = 'check_violation', TABLE = 'sales', CONSTRAINT = 'tg_sales_credit_mechanic';
      END $$`);
    await q.query(`
      CREATE TRIGGER tg_sales_credit_mechanic
        BEFORE INSERT OR UPDATE OF payment_method, mechanic_id ON sales
        FOR EACH ROW
        WHEN (NEW.payment_method = 'เครดิตช่าง' AND NEW.mechanic_id IS NULL AND current_user = '${APP_ROLE}')
        EXECUTE FUNCTION refuse_credit_bill_without_mechanic()`);
  }

  async down(q: QueryRunner): Promise<void> {
    await q.query(`DROP TRIGGER tg_sales_credit_mechanic ON sales`);
    await q.query(`DROP FUNCTION refuse_credit_bill_without_mechanic()`);
  }
}
