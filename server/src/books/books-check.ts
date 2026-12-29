import type { EntityManager } from 'typeorm';

/** One rule that does not hold: how many rows, and by how much (baht, pieces or points). */
export interface BookDifference {
  check: string;
  count: number;
  off: string;
}

/**
 * Things that happen in a normal week and that the shop already sees elsewhere: a shift closed
 * without a count, a drawer below zero, a number skipped by a till that was offline, a number of
 * last month. Compared and logged, but no reason to wake anybody.
 */
const NORMAL = ['21', '22', '24', '25'];
export const isAlarming = (d: BookDifference): boolean => !NORMAL.includes(d.check.slice(0, 2));

/** Longer than this and something is wrong with the plan; the shop's queries must not wait for it. */
const TIMEOUT_MS = 20_000;

/**
 * Compares every running total, stock and document of ONE shop with what it is made of. Reads
 * only. Needs a transaction with `app.tenant_id` set and row level security on (`pos_app`): the
 * SQL itself does not name the shop.
 *
 * An empty answer = the books agree. An imported shop never gets there: it starts with balances
 * its bills do not explain, so look at what CHANGES (`books-check.store.ts`).
 */
export async function checkBooks(manager: EntityManager): Promise<BookDifference[]> {
  await manager.query(`SET LOCAL statement_timeout = ${TIMEOUT_MS}`);
  // The planner cannot see how big the parts below get: with nested loops it takes minutes, and
  // compiling the plan (JIT) alone took 8 s. One core is enough at night.
  await manager.query(`SET LOCAL enable_nestloop = off`);
  await manager.query(`SET LOCAL jit = off`);
  await manager.query(`SET LOCAL max_parallel_workers_per_gather = 0`);
  return (await manager.query(BOOKS_SQL)) as BookDifference[];
}

// "native" / `device_id IS NOT NULL`: written by this server. Imported history lacks shifts and
// movements, so checks that need them look only at rows that have them.
const BOOKS_SQL = `
WITH
sl AS (SELECT tenant_id, sale_id, sum(qty*price) AS amt, count(*) AS n FROM sale_items GROUP BY 1,2),
rl AS (SELECT tenant_id, return_id, sum(qty*price) AS amt FROM return_items GROUP BY 1,2),
notes AS (SELECT tenant_id, sale_id, count(*) AS n, sum(refund_total) AS total, max(date) AS last,
                 sum(refund_total) FILTER (WHERE refund_method='หักจากเครดิต') AS deducted
            FROM returns GROUP BY 1,2),
s AS (SELECT s.*, COALESCE(sl.amt,0) AS lines_amt, sl.n AS lines_n, COALESCE(no.n,0) AS notes_n,
             COALESCE(no.total,0) AS refunded, COALESCE(no.deducted,0) AS deducted,
             (s.voided AND no.n IS NULL) AS manual_void
        FROM sales s LEFT JOIN sl ON sl.tenant_id=s.tenant_id AND sl.sale_id=s.id
                     LEFT JOIN notes no ON no.tenant_id=s.tenant_id AND no.sale_id=s.id),
soldq AS (SELECT tenant_id, sale_id, product_id, sum(qty) AS qty FROM sale_items GROUP BY 1,2,3),
backq AS (SELECT r.tenant_id, r.sale_id, i.product_id, sum(i.qty) AS qty
            FROM returns r JOIN return_items i ON i.tenant_id=r.tenant_id AND i.return_id=r.id GROUP BY 1,2,3),
q AS (SELECT o.tenant_id, o.sale_id, sum(o.qty) AS sold, sum(COALESCE(b.qty,0)) AS back
        FROM soldq o LEFT JOIN backq b USING (tenant_id, sale_id, product_id) GROUP BY 1,2),
-- movement ids are UUIDv7 made under the product's row lock, so id order = the order it happened
-- (date is the transaction's start and can be out of order between two tills).
mv AS (SELECT m.*, lag(stock_after) OVER w AS prev, lead(id) OVER w IS NULL AS is_last
         FROM movements m WINDOW w AS (PARTITION BY tenant_id, product_id ORDER BY id)),
cash_docs AS (
  SELECT tenant_id, 'sale' AS k, shift_id, date, device_id IS NOT NULL AS native, total AS amt FROM sales
  UNION ALL SELECT tenant_id, 'return', shift_id, date, false, refund_total FROM returns
  UNION ALL SELECT tenant_id, 'credit_payment', shift_id, date, payment_method IS NOT NULL, amount FROM credit_payments),
-- what the bills say the running totals should be
mb AS (SELECT tenant_id, mechanic_id, sum(CASE WHEN payment_method='เครดิตช่าง' THEN total ELSE 0 END - deducted) AS bal, sum(total-refunded) AS sales
         FROM s WHERE mechanic_id IS NOT NULL AND NOT manual_void GROUP BY 1,2),
mp AS (SELECT tenant_id, mechanic_id, sum(amount) AS paid FROM credit_payments GROUP BY 1,2),
-- the owner was told: the tab stopped at 0 (review-items/credit-not-deducted.ts)
mt AS (SELECT tenant_id, (details->>'mechanicId')::uuid AS mechanic_id, sum((details->>'notDeducted')::numeric) AS told
         FROM owner_review_items WHERE kind='credit_not_deducted' GROUP BY 1,2),
-- the counter confirmed a payment above the tab, which stopped at 0 (credit-payments.service.ts)
mo AS (SELECT tenant_id, entity_id AS mechanic_id, sum((after->>'amount')::numeric - (after->>'creditBalanceBefore')::numeric) AS over
         FROM audit_log WHERE action='mechanic.credit_payment_overpayment' GROUP BY 1,2),
mech AS (SELECT m.tenant_id, m.id, m.credit_balance, m.total_sales, COALESCE(mb.bal,0)-COALESCE(mp.paid,0)+COALESCE(mt.told,0)+COALESCE(mo.over,0) AS bal, COALESCE(mb.sales,0) AS sales
   FROM mechanics m LEFT JOIN mb ON mb.tenant_id=m.tenant_id AND mb.mechanic_id=m.id LEFT JOIN mp ON mp.tenant_id=m.tenant_id AND mp.mechanic_id=m.id
   LEFT JOIN mt ON mt.tenant_id=m.tenant_id AND mt.mechanic_id=m.id LEFT JOIN mo ON mo.tenant_id=m.tenant_id AND mo.mechanic_id=m.id),
cust AS (SELECT c.tenant_id, c.id, c.points, c.total_spend,
   COALESCE(sum(s.total - s.refunded) FILTER (WHERE NOT s.manual_void),0) AS spend,
   COALESCE(sum(s.points_granted - CASE WHEN s.total>0 THEN floor(s.points_granted*least(s.refunded,s.total)/s.total) ELSE 0 END)
            FILTER (WHERE NOT s.manual_void),0) AS pts
   FROM customers c LEFT JOIN s ON s.tenant_id=c.tenant_id AND s.customer_id=c.id GROUP BY 1,2,3,4),
docs AS (
  SELECT tenant_id, receipt_no AS no, date FROM sales UNION ALL SELECT tenant_id, cn_no, date FROM returns
  UNION ALL SELECT tenant_id, receipt_no, date FROM credit_payments UNION ALL SELECT tenant_id, po_no, created_at FROM purchase_orders
  UNION ALL SELECT tenant_id, quote_no, date FROM quotes),
dn AS (SELECT d.tenant_id, d.date, m[1] AS p, m[2]::int AS dev, m[3] AS period, m[4]::int AS seq
         FROM docs d, regexp_match(d.no, '^(RC|CN|CP|PO|QT)([0-9]{2})-([0-9]{4}-[0-9]{2})-([0-9]{4})$') m WHERE m IS NOT NULL),
top AS (SELECT tenant_id, p, dev, period, max(seq) AS hi, min(seq) AS lo, count(*) AS n FROM dn GROUP BY 1,2,3,4),
cashflow AS (
  SELECT tenant_id, shift_id, total AS amt FROM s WHERE payment_method='เงินสด' AND NOT manual_void
  UNION ALL SELECT tenant_id, shift_id, amount FROM credit_payments WHERE payment_method='เงินสด'
  UNION ALL SELECT tenant_id, shift_id, -refund_total FROM returns WHERE refund_method='เงินสด'
  UNION ALL SELECT tenant_id, shift_id, CASE type WHEN 'in' THEN amount ELSE -amount END FROM drawer_entries),
sh AS (SELECT h.tenant_id, h.id, h.closed_at, h.physical_cash, h.starting_cash+COALESCE(f.amt,0) AS expected
   FROM shifts h LEFT JOIN (SELECT tenant_id, shift_id, sum(amt) AS amt FROM cashflow GROUP BY 1,2) f ON f.tenant_id=h.tenant_id AND f.shift_id=h.id),
bad(tenant_id, chk, off) AS (
  SELECT tenant_id, '01 bill: lines, discount and total do not add up', abs(lines_amt-subtotal)+abs(subtotal-discount-total) FROM s
   WHERE abs(lines_amt-subtotal)>0.01 OR abs(subtotal-discount-total)>0.02 OR least(subtotal,discount,total)<0
  UNION ALL SELECT tenant_id, '02 bill without lines', total FROM s WHERE lines_n IS NULL
  UNION ALL SELECT r.tenant_id, '03 credit note: lines, discount and total do not add up', abs(COALESCE(rl.amt,0)-r.refund_subtotal)+abs(r.refund_subtotal-r.refund_discount-r.refund_total)
    FROM returns r LEFT JOIN rl ON rl.tenant_id=r.tenant_id AND rl.return_id=r.id
   WHERE COALESCE(rl.amt,0)<>r.refund_subtotal OR r.refund_subtotal-r.refund_discount<>r.refund_total OR r.refund_total<0
  UNION ALL SELECT b.tenant_id, '04 more pieces returned than sold', b.qty-COALESCE(o.qty,0) FROM backq b LEFT JOIN soldq o USING (tenant_id,sale_id,product_id) WHERE b.qty>COALESCE(o.qty,0)
  UNION ALL SELECT tenant_id, '05 more money returned than paid, or not all of it for a whole bill', abs(refunded-total) FROM s WHERE refunded>total OR (voided AND notes_n>0 AND refunded<>total)
  UNION ALL SELECT s.tenant_id, '06 bill fully returned but not voided, or voided with goods left', s.total FROM s JOIN q ON q.tenant_id=s.tenant_id AND q.sale_id=s.id
   WHERE s.notes_n>0 AND s.voided <> (q.back>=q.sold)
  UNION ALL SELECT tenant_id, '07 stock ledger has a break', abs(stock_after-prev-delta) FROM mv
   WHERE prev IS NOT NULL AND stock_after <> CASE WHEN type='adjustment-out' THEN greatest(0,prev+delta) ELSE prev+delta END
  UNION ALL SELECT p.tenant_id, '08 stock is not what its last movement left', abs(p.stock-mv.stock_after) FROM mv JOIN products p ON p.tenant_id=mv.tenant_id AND p.id=mv.product_id
   WHERE mv.is_last AND p.stock<>mv.stock_after
  UNION ALL SELECT s.tenant_id, '09 bill and its stock movements differ', abs(o.qty+COALESCE(m.delta,0)) FROM s JOIN soldq o ON o.tenant_id=s.tenant_id AND o.sale_id=s.id
    LEFT JOIN movements m ON m.tenant_id=s.tenant_id AND m.type='sale' AND m.ref_id=s.id AND m.product_id=o.product_id
   WHERE s.device_id IS NOT NULL AND o.qty+COALESCE(m.delta,0)<>0
  UNION ALL SELECT s.tenant_id, '10 voided bill: goods not put back', abs(o.qty-COALESCE(m.delta,0)) FROM s JOIN soldq o ON o.tenant_id=s.tenant_id AND o.sale_id=s.id
    LEFT JOIN movements m ON m.tenant_id=s.tenant_id AND m.type='void' AND m.ref_id=s.id AND m.product_id=o.product_id
   WHERE s.device_id IS NOT NULL AND s.manual_void AND o.qty<>COALESCE(m.delta,0)
  UNION ALL SELECT x.tenant_id, '11 credit note and its stock movements differ', abs(x.qty-COALESCE(m.delta,0))
    FROM (SELECT i.tenant_id, i.return_id, i.product_id, sum(i.qty) AS qty FROM return_items i GROUP BY 1,2,3) x
    JOIN returns r ON r.tenant_id=x.tenant_id AND r.id=x.return_id JOIN sales s ON s.tenant_id=r.tenant_id AND s.id=r.sale_id
    LEFT JOIN movements m ON m.tenant_id=x.tenant_id AND m.type='return' AND m.ref_id=x.return_id AND m.product_id=x.product_id
   WHERE s.device_id IS NOT NULL AND x.qty<>COALESCE(m.delta,0)
  UNION ALL SELECT m.tenant_id, '12 stock movement without its document', abs(m.delta) FROM movements m
   WHERE m.ref_id IS NOT NULL AND CASE m.type WHEN 'sale' THEN NOT EXISTS (SELECT 1 FROM sales d WHERE d.tenant_id=m.tenant_id AND d.id=m.ref_id)
     WHEN 'void' THEN NOT EXISTS (SELECT 1 FROM sales d WHERE d.tenant_id=m.tenant_id AND d.id=m.ref_id AND d.voided)
     WHEN 'return' THEN NOT EXISTS (SELECT 1 FROM returns d WHERE d.tenant_id=m.tenant_id AND d.id=m.ref_id)
     WHEN 'receive' THEN NOT EXISTS (SELECT 1 FROM purchase_orders d WHERE d.tenant_id=m.tenant_id AND d.id=m.ref_id AND d.status='received') ELSE true END
  UNION ALL SELECT tenant_id, '13 mechanic owes other than his bills say', abs(credit_balance-bal) FROM mech WHERE credit_balance<>bal
  UNION ALL SELECT tenant_id, '14 mechanic total sales differ from his bills', abs(total_sales-sales) FROM mech WHERE total_sales<>sales
  UNION ALL SELECT tenant_id, '15 customer spend differs from the bills', abs(total_spend-spend) FROM cust WHERE total_spend<>spend
  UNION ALL SELECT tenant_id, '16 customer points differ from the bills', abs(points-pts) FROM cust WHERE points<>pts
  UNION ALL SELECT tenant_id, '17 credit bill without a mechanic', total FROM s WHERE payment_method='เครดิตช่าง' AND mechanic_id IS NULL AND NOT voided
  UNION ALL SELECT tenant_id, '18 money taken outside any shift ('||k||')', amt FROM cash_docs WHERE native AND shift_id IS NULL
  UNION ALL SELECT d.tenant_id, '19 shift named on a document does not exist ('||k||')', amt FROM cash_docs d WHERE shift_id IS NOT NULL
     AND NOT EXISTS (SELECT 1 FROM shifts h WHERE h.tenant_id=d.tenant_id AND h.id=d.shift_id)
  UNION ALL SELECT d.tenant_id, '20 document dated outside its shift ('||k||')', amt FROM cash_docs d JOIN shifts h ON h.tenant_id=d.tenant_id AND h.id=d.shift_id
   WHERE d.date<h.opened_at-interval '5 min' OR d.date>COALESCE(h.closed_at,'infinity')+interval '5 min'
  UNION ALL SELECT tenant_id, '21 closed shift without a cash count', expected FROM sh WHERE closed_at IS NOT NULL AND physical_cash IS NULL
  UNION ALL SELECT tenant_id, '22 drawer below zero', -expected FROM sh WHERE expected<0
  UNION ALL SELECT t.tenant_id, '23 number counter behind the numbers in use ('||t.p||')', t.hi-COALESCE(c.last_no,0) FROM top t
    JOIN devices d ON d.tenant_id=t.tenant_id AND d.device_no=t.dev LEFT JOIN doc_counters c ON c.tenant_id=t.tenant_id AND c.device_id=d.id AND c.period=t.period
     AND c.doc_type=CASE t.p WHEN 'RC' THEN 'receipt' WHEN 'CN' THEN 'cn' WHEN 'CP' THEN 'cp' WHEN 'PO' THEN 'po' ELSE 'quote' END
   WHERE COALESCE(c.last_no,0)<t.hi
  UNION ALL SELECT tenant_id, '24 numbers missing in the series ('||p||')', hi-n FROM top WHERE p IN ('RC','CN','CP') AND hi<>n
  UNION ALL SELECT dn.tenant_id, '25 number belongs to another month than the document ('||p||')', 0 FROM dn JOIN tenants t ON t.id=dn.tenant_id
   WHERE period <> (extract(year FROM dn.date AT TIME ZONE t.timezone)::int+543)||to_char(dn.date AT TIME ZONE t.timezone,'-MM')
  UNION ALL SELECT o.tenant_id, '26 bill names a product that does not exist', o.qty FROM soldq o WHERE NOT EXISTS (SELECT 1 FROM products p WHERE p.tenant_id=o.tenant_id AND p.id=o.product_id)
  UNION ALL SELECT tenant_id, '27 movement direction does not fit its type', abs(delta) FROM movements WHERE CASE WHEN type IN ('sale','adjustment-out') THEN delta>0 ELSE delta<0 END
  UNION ALL SELECT x.tenant_id, '28 quote turned into a bill that does not exist', 0 FROM quotes x WHERE x.converted_sale_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM sales d WHERE d.tenant_id=x.tenant_id AND d.id=x.converted_sale_id)
  UNION ALL SELECT tenant_id, '29 payment method nobody counts', total FROM s WHERE payment_method NOT IN ('เงินสด','โอน/QR','เครดิตช่าง')
)
SELECT chk AS check, count(*)::int AS count, sum(off)::numeric(16,2)::text AS off FROM bad GROUP BY chk ORDER BY chk`;
