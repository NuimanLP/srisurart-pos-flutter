import type { MigrationInterface, QueryRunner } from 'typeorm';

export class QaProbe1788652805500 implements MigrationInterface {
  name = 'QaProbe1788652805500';

  async up(q: QueryRunner): Promise<void> {
    await q.query(`ALTER TABLE sales ADD COLUMN qa_probe text NOT NULL`);
  }

  async down(q: QueryRunner): Promise<void> {
    await q.query(`ALTER TABLE sales DROP COLUMN qa_probe`);
  }
}
