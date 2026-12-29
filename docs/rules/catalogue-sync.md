# Catalogue and sync cursors

> Moved verbatim from `CLAUDE.md` on 2026-10-23 (docs review R9). These rules still bind; `CLAUDE.md`'s index says when to read this file.
> Scope: `server/src/products/`, `GET /products` pull, part-number uniqueness, PO receive.

**Catalogue/sync (`server/src/products/`):**
- `GET /products?updatedSince=&afterId=` is a **microsecond**-precision keyset cursor —
  a millisecond timestamp skips or re-serves rows sharing one bill's `now()`.
- **The client's pull of products / customers / mechanics** (`frontend/lib/data/sync/single_pull.dart`): one
  runs at a time per repository and other callers wait for it, except `forceFull` and `getAllFresh` (stock
  counts), which wait and then run their own: they must see what the server has after they asked. Each page
  is written in one transaction with its cursor (never past a protected row), so a pull
  that is cut short goes on from there. A protected product, one in any op of the outbox, `rejected` ones too,
  keeps its local stock and its local `updatedAt`; the pull after that op ends reads the server's figure. 🔴 So a cursor in `sync_cursors` does not mean that the catalogue is
  complete. Rows that share one `updated_at` (an import) are read again from the first of them.
- Part-number uniqueness is a Postgres constraint (`uq_products_partno_ci`), not an app
  check; check `EXPLAIN` as `pos_app`, never as superuser (RLS changes the plan).
- PO receive lock order: PO row → products in id order; weighted-average cost rounds
  satang half-up (deliberately differs from the Dart client's float `round2`).
