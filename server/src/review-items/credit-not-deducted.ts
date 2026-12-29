import type { EntityManager } from 'typeorm';
import { fromSatang, satangOf } from '../common/money.js';
import { ReviewItemsService } from './review-items.service.js';

/**
 * A credit note "off the tab", or the void of a credit bill, takes [amount] off a tab that may
 * hold less, because the mechanic has already paid. The tab stops at 0 (01 §7.3), and the rest is
 * the mechanic's money: it goes into the answer and to the owner instead of vanishing.
 *
 * [balance] is the tab before the deduction, read under the mechanic's row lock.
 */
export async function flagCreditNotDeducted(
  manager: EntityManager,
  tenantId: string,
  balance: string,
  amountSatang: number,
  document: {
    /** The credit note, or the voided bill. */
    refId: string;
    mechanicId: string;
    mechanicName: string | null;
    receiptNo: string;
    saleId: string;
    cnNo: string | null;
  },
): Promise<string> {
  const missing = fromSatang(Math.max(0, amountSatang - satangOf(balance)));
  if (satangOf(missing) > 0) {
    const { refId, ...details } = document;
    await ReviewItemsService.insertIn(manager, tenantId, {
      kind: 'credit_not_deducted',
      refId,
      details: { ...details, amount: fromSatang(amountSatang), notDeducted: missing },
    });
  }
  return missing;
}

/** What {@link flagCreditNotDeducted} answered for this document, for a replay of it. */
export async function creditNotDeductedOf(
  manager: EntityManager,
  tenantId: string,
  refId: string,
): Promise<string> {
  const rows = (await manager.query(
    `SELECT details->>'notDeducted' AS missing FROM owner_review_items
      WHERE tenant_id = $1::uuid AND kind = 'credit_not_deducted' AND ref_id = $2`,
    [tenantId, refId],
  )) as { missing: string }[];
  return rows[0]?.missing ?? '0.00';
}
