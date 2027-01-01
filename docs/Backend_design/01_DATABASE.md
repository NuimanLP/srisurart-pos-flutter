# 01 — Database Design (PostgreSQL, multi-tenant)

> ℹ️ **2026-09-08:** CouchDB ถูกเสนอแทนไฟล์นี้และ**ปฏิเสธ**วันเดียวกัน ([ADR-0012](adr/0012-couchdb-replaces-postgres.md)) —
> ไฟล์นี้เป็นของจริงตามเดิม · ของแถมจากรอบนั้น: scrutinize รอบ 4 ([`06 §9`](06_COUCHDB_REVISION.md) B1/B2/B4/B5 อ้างบรรทัด Dart)
> ยืนยันว่ายอดสะสม (§7.3) และ `adjustStock` (§7.6) clamp ตอน**เขียน**ทีละ operation ไม่ใช่ sum แล้ว clamp ตอนอ่าน ·
> การขาย §7.1 ยัง strict/throw · void/reversal ขึ้นกับลำดับ — คนเขียน #20–#24 พอร์ตให้ตรง

> **สำหรับทีม backend:** นี่คือ "หน้าตาของ database" ที่ถามถึง
> แอปเดิมเก็บทุกอย่างใน SQLite บนเครื่อง (Drift) **20 ตาราง** — เอกสารนี้แปลงเป็น PostgreSQL
> พร้อมเพิ่มตารางที่จำเป็นเมื่อมี backend + หลายร้าน (multi-tenant)
> **ฐานข้อมูลจริงวันนี้มี 31 ตาราง** (ตรวจกับ `server/src/db/migrations/` 2026-09-23, +1 เมื่อ 2026-10-10, +1 เมื่อ 2026-10-12):
> 27 ตารางจาก `InitialSchema` + `import_jobs` (#239) + `owner_review_items` (08 §2 C6) + `payment_accounts` (บัญชีรับเงิน QR, §5.8) + `sale_photos` (รูปหลักฐานตอนขาย, migration `1788652805200-SalePhotos` — DDL และกติกาอยู่ที่ [`10_SALE_PHOTO_EVIDENCE.md §5.1`](10_SALE_PHOTO_EVIDENCE.md): ไม่มี FK ไป `sales`, `pos_app` ได้แค่ `SELECT, INSERT`) · `products.image_key` (รูปสินค้า, §5.8, 2026-10-10) ไม่ใช่ตารางใหม่
> — `change_log` **ไม่สร้าง** (เคาะ 2026-09-15, #191 — ดู §5.1)
> `platform_admins` เพิ่มเข้ามาตาม [ADR-0002](adr/0002-platform-admin-plane.md)
>
> 🔴 **แหล่งความจริงของ schema คือไฟล์ migration** ไม่ใช่ DDL ในเอกสารนี้ — DDL ข้างล่างเป็นภาพอธิบาย
> ถ้าสองที่ไม่ตรงกัน ให้เชื่อ migration แล้วแก้เอกสารนี้
>
> Business rule ทั้งหมดที่เขียนในนี้ถอดมาจาก `pos/db.js` (แอป JS ตัวเดิม) และ `CONTRACT.md`
> **ห้ามแก้ค่าคงที่/สูตร** โดยไม่คุยกัน เพราะมันคือ behaviour ที่ร้านใช้จริงอยู่ทุกวัน

---

## 1. ภาพรวมโดเมน

ร้านขายอะไหล่รถยนต์ 1 ร้าน มีงาน 6 กลุ่ม:

| โดเมน | ทำอะไร | ตารางหลัก |
|---|---|---|
| **Catalog / Stock** | อะไหล่, หมวดหมู่, ซัพพลายเออร์, ประวัติการเคลื่อนไหวสต็อก | `products`, `categories`, `suppliers`, `movements` |
| **Selling** | ขายหน้าร้าน (ตัดสต็อก), ใบเสนอราคา, พักบิล | `sales`, `sale_items`, `quotes`, `quote_items`, `parked_sales` |
| **Returns** | รับคืนสินค้า / ออกใบลดหนี้ (credit note) | `returns`, `return_items` |
| **Purchasing** | ใบสั่งซื้อเข้าร้าน + รับของ (คิดต้นทุนเฉลี่ยถ่วงน้ำหนัก) | `purchase_orders`, `po_items` |
| **People & Credit** | ลูกค้า (แต้มสะสม), ช่าง (วงเงินเครดิต), การชำระเครดิต | `customers`, `mechanics`, `credit_payments` |
| **Cash / Shift** | เปิด-ปิดลิ้นชัก, เงินเข้า-ออกระหว่างวัน, รายงานปิดร้าน | `shifts`, `drawer_entries` |

จุดที่ **ห้ามพลาด**: การขาย 1 ครั้ง = transaction เดียวที่แตะ 5 ตาราง
(`sales` + `sale_items` + `products.stock` + `movements` + `customers`/`mechanics`)
ถ้าพังกลางทางต้อง rollback ทั้งหมด — ดู [§7.1](#71-การขาย-savesale--transaction-ที่สำคัญที่สุด)

---

## 2. Multi-tenant model ที่เอกสารนี้ใช้

<a id="keys"></a>

### 2.0 ก่อนอ่าน DDL — เรื่อง key ที่ต้องเข้าใจก่อน

DDL ใน [§5](#5-ddl-เต็ม) เขียนบรรทัด `PRIMARY KEY (tenant_id, id)` แทบทุกตาราง
อ่านผ่าน ๆ แล้วเหมือนมี primary key สองอัน — **ไม่ใช่** อ่านตารางนี้ก่อน

| Key | เอาไว้ทำอะไร | ตัวอย่างในเอกสารนี้ |
|---|---|---|
| **Primary Key (PK)** | ระบุแถวได้แน่นอน ห้ามซ้ำ ห้ามว่าง — **1 ตารางมีได้อันเดียว** | `PRIMARY KEY (tenant_id, id)` ของ `products` |
| **Composite Key** | key อันเดียวที่ประกอบจากหลายคอลัมน์ | `sale_items` ใช้ `(tenant_id, sale_id, line_no)` |
| **Foreign Key (FK)** | ชี้ไปหาแถวในตารางอื่น — ของเราพา `tenant_id` ไปด้วยเสมอ | `(tenant_id, sale_id) → sales (tenant_id, id)` |
| **Unique Key** | ห้ามค่าซ้ำ แต่ไม่ใช่ PK | `UNIQUE (tenant_id, receipt_no)` บน `sales` |
| **Natural Key** | key ที่มีความหมายในโลกจริง | `products.part_no` (เลขอะไหล่บนกล่อง) — บังคับด้วย `uq_products_partno` ซึ่งไม่ซ้ำ **ต่อร้าน** และ **เฉพาะแถวที่ยังไม่ถูกลบ** (`WHERE deleted_at IS NULL`) → ยังไม่ใช่ candidate key เต็มตัว **นี่คือเหตุผลที่เราใช้ surrogate key เป็น PK แทน** |
| **Surrogate Key** | key ที่ระบบสร้างเอง ไม่มีความหมาย | `products.id` = `"0198e3a0-1b2c-7d4e-8f50-6a7b8c9d0e12"` (UUIDv7, #616), `tenants.id` = UUID |

> **`PRIMARY KEY (tenant_id, id)` คือ PK อันเดียว ที่ประกอบจาก 2 คอลัมน์**
> ไม่ใช่ "PK ของ `tenant_id`" กับ "PK ของ `id`" แยกกันคนละอัน — 1 ตารางมี PK ได้อันเดียวเท่านั้น
> เทียบกับตึกหอพัก: เลขห้อง `"101"` ซ้ำได้ทุกตึก บอกแค่ "ห้อง 101" ยังชี้ไม่ถูก ต้องบอก "ตึก A ห้อง 101"
> → `(tenant_id, id)` = `(ตึก, ห้อง)` — `id` ซ้ำข้ามร้านได้ แต่คู่กับ `tenant_id` แล้วไม่ซ้ำแน่นอน
> คำอธิบายเต็ม (candidate / alternate key ด้วย) อยู่ที่ [`00_BASICS.md` §5.1](00_BASICS.md#keys)

```sql
-- (ย่อ — ของจริงอยู่ที่ §5 เช่น ON DELETE CASCADE ของ FK)
CREATE TABLE sale_items (
  tenant_id  UUID NOT NULL,
  sale_id    UUID NOT NULL,
  line_no    INT  NOT NULL,
  ...
  PRIMARY KEY (tenant_id, sale_id, line_no),   -- PK "อันเดียว" ที่ประกอบจาก 3 คอลัมน์ (composite)
  FOREIGN KEY (tenant_id, sale_id)             -- FK ก็ composite: พา tenant_id ไปด้วย
    REFERENCES sales (tenant_id, id)           -- ชี้ไปที่ PK ของ sales ซึ่งก็คือ (tenant_id, id)
);
```

### 2.1 โมเดลที่เลือก

เลือก **Shared database + shared schema + `tenant_id` ทุกตาราง + PostgreSQL RLS**
(เหตุผลและทางเลือกอื่นอยู่ใน [`03_ARCHITECTURE.md` §5](03_ARCHITECTURE.md#5-multi-tenant--3-ทางเลือก))

กติกา 4 ข้อ ที่ต้องทำให้ครบ ไม่งั้น multi-tenant จะรั่ว:

1. **ทุกตารางธุรกิจมี `tenant_id UUID NOT NULL`** — ไม่มีข้อยกเว้น
2. **Primary key มีอันเดียว แต่เป็นแบบ composite คือประกอบจาก 2 คอลัมน์ `(tenant_id, id)`**
   (ไม่ใช่ PK สองอัน — ดู [§2.0](#20-ก่อนอ่าน-ddl--เรื่อง-key-ที่ต้องเข้าใจก่อน)) และ **foreign key ก็พา `tenant_id` ไปด้วย**
   ```sql
   FOREIGN KEY (tenant_id, sale_id) REFERENCES sales (tenant_id, id)
   ```
   → ทำให้ "อ้างข้ามร้าน" เป็นไปไม่ได้ในระดับโครงสร้าง ไม่ต้องหวังพึ่ง `WHERE` ที่โปรแกรมเมอร์ลืมใส่
3. **Unique constraint ทุกตัวต้องขึ้นต้นด้วย `tenant_id`**
   เช่น เลขที่ใบเสร็จซ้ำกันข้ามร้านได้ แต่ห้ามซ้ำในร้านเดียวกัน → `UNIQUE (tenant_id, receipt_no)`
4. **เปิด RLS เป็นตาข่ายชั้นสุดท้าย** (ดู [§8](#8-row-level-security-rls))

```mermaid
flowchart LR
  subgraph app["NestJS instance"]
    G["JwtAuthGuard<br/>ตรวจลายเซ็น + aud"] --> T["TenantGuard<br/>เช็ค tenants.status (ADR-0003)<br/>แล้ว setRequestTenant()"]
    T --> H["Handler → TenantService.runTx(fn)<br/>BEGIN + set_config('app.tenant_id', …, true)"]
    H --> S["Service / Repository"]
  end
  S --> PG[("PostgreSQL<br/>RLS: tenant_id = current_setting('app.tenant_id')")]
  style PG fill:#1e3a5f,color:#fff
```

**ข้อควรระวัง:** `set_config(…, true)` (= `SET LOCAL`) มีผลเฉพาะใน transaction ถ้าใช้ connection pool
แล้วไม่ได้อยู่ใน transaction ค่าอาจติดไปกับ connection ตัวถัดไป → ทุกการแตะ DB ของร้านต้องผ่าน
`TenantService.runTx(fn)` เสมอ

> **แก้ 2026-09-23 ตาม ADR-0003 amendment (Accepted, มีผลตั้งแต่ `tx.4` 2026-09-14):**
> แยก **"ใครตัดสิน"** ออกจาก **"ใครลงมือ"**
> - `TenantGuard` ยังเป็นที่เดียวที่ตัดสินว่า request เป็นร้านไหนและเช็ค `tenants.status` —
>   แต่แค่เก็บคำตัดสินลง request scope ด้วย `setRequestTenant()` **ไม่ได้** `SET LOCAL` เอง
> - transaction อยู่ใน **handler**: `TenantService.runTx(fn)` เปิด/commit เอง และเป็นคนเรียก
>   `set_config('app.tenant_id', …, true)` จากค่าใน scope
> - 🔴 `runTx` **ไม่รับ tenant id เป็นพารามิเตอร์** — ห้ามกลับไปเป็น `runTx(tid, fn)`
> - ยังไม่มี `TenantInterceptor` แยก (ข้อห้ามเดิมของ ADR-0003 ข้อ 3 ยังอยู่)
> - ห้าม component ใดขอ pool connection ใบที่สองภายใน request เดียว (#162 — pool deadlock)

---

## 3. ER Diagram

แบ่ง 3 รูปเพื่อให้อ่านออก (ทุกตารางมี `tenant_id` เหมือนกันหมด จึงไม่วาดเส้นไป `tenants` ทุกเส้น)

> ⚠️ Mermaid ติดป้าย `PK` ได้ทีละคอลัมน์ เขียน composite key ไม่ได้ — ถ้าติด `PK` สองบรรทัดจะอ่านเหมือน PK สองอัน รูปข้างล่างจึง**ไม่ใช้ป้าย `PK`/`UK` กับ key ที่ประกอบจากหลายคอลัมน์** แต่เขียนไว้ในช่องหมายเหตุแทน: `"PK ร่วม (tenant_id, id)"` แปลว่าทุกคอลัมน์ที่มีหมายเหตุนี้ **รวมกันเป็น PK อันเดียว** (ดู [§2.0](#20-ก่อนอ่าน-ddl--เรื่อง-key-ที่ต้องเข้าใจก่อน)) · ป้าย `FK` บน `tenant_id` คือ FK ไป `tenants` · `UNIQUE (tenant_id, receipt_no)` ก็คือ unique ต่อร้าน ไม่ใช่ `receipt_no` เดี่ยว · ป้าย `PK`/`UK` ที่เหลือ (ตาราง `TENANTS`) เป็น key คอลัมน์เดียวจริง

### 3.1 Selling & Returns

```mermaid
erDiagram
    TENANTS ||--o{ SALES : "has"
    CUSTOMERS ||--o{ SALES : "อาจผูก"
    MECHANICS ||--o{ SALES : "อาจผูก"
    SALES ||--|{ SALE_ITEMS : "มี"
    PRODUCTS ||--o{ SALE_ITEMS : "อ้างถึง"
    SALES ||--o{ RETURNS : "ถูกคืน"
    RETURNS ||--|{ RETURN_ITEMS : "มี"
    MECHANICS ||--o{ CREDIT_PAYMENTS : "จ่ายเครดิต"
    QUOTES ||--|{ QUOTE_ITEMS : "มี"

    SALES {
        uuid tenant_id FK "PK ร่วม (tenant_id, id)"
        uuid id "PK ร่วม (tenant_id, id)"
        text receipt_no "UNIQUE (tenant_id, receipt_no)"
        numeric subtotal
        numeric discount
        numeric total
        text payment_method
        uuid customer_id FK
        uuid mechanic_id FK
        numeric mechanic_delta
        int points_granted
        timestamptz date
        boolean voided
    }
    SALE_ITEMS {
        uuid tenant_id FK "PK ร่วม (tenant_id, sale_id, line_no)"
        uuid sale_id FK "PK ร่วม (tenant_id, sale_id, line_no)"
        int line_no "PK ร่วม (tenant_id, sale_id, line_no)"
        uuid product_id
        text name
        int qty
        numeric price
    }
    RETURNS {
        uuid tenant_id FK "PK ร่วม (tenant_id, id)"
        uuid id "PK ร่วม (tenant_id, id)"
        text cn_no "UNIQUE (tenant_id, cn_no)"
        uuid sale_id FK
        numeric refund_total
        text refund_method
        timestamptz date
    }
    QUOTES {
        uuid tenant_id FK "PK ร่วม (tenant_id, id)"
        uuid id "PK ร่วม (tenant_id, id)"
        text quote_no "UNIQUE (tenant_id, quote_no)"
        text status
        timestamptz valid_until
        numeric total
    }
```

### 3.2 Catalog, Stock & Purchasing

```mermaid
erDiagram
    CATEGORIES ||--o{ PRODUCTS : "จัดกลุ่ม"
    PRODUCTS ||--o{ SUPPLIERS : "ซื้อจากได้หลายเจ้า"
    PRODUCTS ||--o{ MOVEMENTS : "ประวัติสต็อก"
    PURCHASE_ORDERS ||--|{ PO_ITEMS : "มี"
    PO_ITEMS }o--o| PRODUCTS : "match ด้วย part_no"

    PRODUCTS {
        uuid tenant_id FK "PK ร่วม (tenant_id, id)"
        uuid id "PK ร่วม (tenant_id, id)"
        text part_no "UNIQUE (tenant_id, part_no) เฉพาะแถวที่ยังไม่ถูกลบ"
        text name
        text name_th
        text category FK
        text brand
        numeric price
        numeric cost
        int stock
        int min_stock
        text compat
        timestamptz updated_at
    }
    MOVEMENTS {
        uuid tenant_id FK "PK ร่วม (tenant_id, id)"
        uuid id "PK ร่วม (tenant_id, id)"
        uuid product_id FK
        int delta
        text type
        int stock_after
        timestamptz date
    }
    PURCHASE_ORDERS {
        uuid tenant_id FK "PK ร่วม (tenant_id, id)"
        uuid id "PK ร่วม (tenant_id, id)"
        text po_no "UNIQUE (tenant_id, po_no)"
        text supplier
        text status
        timestamptz received_at
    }
```

### 3.3 Cash / Shift + ตารางระบบ (ใหม่)

```mermaid
erDiagram
    TENANTS ||--|{ USERS : "พนักงาน"
    TENANTS ||--o{ DEVICES : "เครื่อง POS"
    TENANTS ||--o{ SHIFTS : "รอบขาย"
    SHIFTS ||--o{ DRAWER_ENTRIES : "เงินเข้า-ออก"
    USERS ||--o{ AUDIT_LOG : "ทำอะไรไว้"
    DEVICES ||--o{ IDEMPOTENCY_KEYS : "ยิงซ้ำกันชน"
    TENANTS ||--o{ OWNER_REVIEW_ITEMS : "รอ owner ตรวจ"
    TENANTS ||--o{ IMPORT_JOBS : "นำเข้าข้อมูล"

    TENANTS {
        uuid id PK
        text code UK
        text shop_name
        text plan
        text status
        text timezone
    }
    USERS {
        uuid tenant_id FK "PK ร่วม (tenant_id, id)"
        uuid id "PK ร่วม (tenant_id, id)"
        text username "UNIQUE (tenant_id, username)"
        text password_hash
        text role "เหลือ 'owner' ค่าเดียว"
        boolean is_active "active ได้ 1 คนต่อร้าน"
    }
    SHIFTS {
        uuid tenant_id FK "PK ร่วม (tenant_id, id)"
        uuid id "PK ร่วม (tenant_id, id)"
        text date_str
        numeric starting_cash
        timestamptz opened_at
        timestamptz closed_at
        numeric physical_cash
        boolean is_active
    }
    OWNER_REVIEW_ITEMS {
        uuid tenant_id FK "PK ร่วม (tenant_id, id)"
        uuid id "PK ร่วม (tenant_id, id)"
        text kind
        uuid ref_id
        jsonb details
        timestamptz reviewed_at
    }
    IMPORT_JOBS {
        uuid tenant_id FK "PK ร่วม (tenant_id, id)"
        uuid id "PK ร่วม (tenant_id, id)"
        text status
        jsonb payload
        timestamptz finished_at
    }
```

---

## 4. Type mapping — Drift/SQLite → PostgreSQL

| Drift (ปัจจุบัน) | PostgreSQL | หมายเหตุ |
|---|---|---|
| `TextColumn` id (`"p1"`, `"s17a3…"`) | **`UUID`** (UUIDv7 ตัวพิมพ์เล็ก) | **แปลงเป็น UUID ทุก id และทุกคอลัมน์ที่ชี้ไปหา entity** (44 คอลัมน์ใน 22 ตาราง) — id ยังสร้างจาก client ตอนออฟไลน์ได้ (`Uuid().v7()`) และจาก server (`newUuid()` ใน `server/src/common/ids.ts`); **Postgres ไม่สร้างเอง** · id ผิดรูปแบบหรือตัวพิมพ์ใหญ่ → `400 INVALID_ID` ไม่ normalise · เหตุผลเดิมที่เก็บ TEXT ("ต้องสร้างได้ตอนออฟไลน์") ไม่เป็นจริงแล้ว เพราะ UUID สร้างออฟไลน์ได้เท่ากัน — ดู ADR-0010 addendum 2026-10-05 (#616). เลขเอกสาร (`receipt_no` ฯลฯ), `idempotency_keys.key`, `tenants.code`, `tax_id`, `categories.name` ยังเป็น TEXT |
| `RealColumn` (เงิน) | **`NUMERIC(12,2)`** | ⚠️ **ห้ามใช้ `double precision`** — แอปเดิมใช้ float + `round2()` ถ้า backend ใช้ float ต่อ ยอดจะเพี้ยนหลักสตางค์แล้วเทียบกับใบเสร็จเก่าไม่ได้ ตั้งค่า TypeORM `transformer` แปลง `string ↔ number` ให้ชัด |
| `IntColumn` (stock, qty, points) | `INTEGER` | |
| `DateTimeColumn` | `TIMESTAMPTZ` | เก็บ UTC, แปลงเป็น `Asia/Bangkok` ที่ client เท่านั้น |
| `customers.createdAt` (TEXT!) | `TIMESTAMPTZ` | ของเดิมเป็น string — ต้อง parse ตอน migrate |
| `BoolColumn` | `BOOLEAN` | |
| `parked_sales.payload` (JSON string) | **`JSONB`** | query ได้, ตรวจ schema ได้ |
| `IntColumn autoIncrement` (`sale_items.rowId`, `shifts.id`) | เปลี่ยนวิธี — ดูด้านล่าง | |

**เรื่อง auto-increment ที่ต้องเปลี่ยน (สำคัญ):**

* `sale_items.rowId` / `po_items` / `return_items` / `quote_items` → เปลี่ยนเป็น **`line_no INT`**
  ที่ client กำหนดเอง (1,2,3…) และ PK = `(tenant_id, <parent>_id, line_no)`
  **เหตุผล:** ทำให้การ retry ยิงบิลเดิมซ้ำเป็น idempotent โดยธรรมชาติ (insert ชนกับ PK แทนที่จะได้แถวซ้ำ)
* `shifts.id` (auto-increment int) → เปลี่ยนเป็น **`UUID`** (v7) ที่ client สร้าง
  **เหตุผล:** เปิดกะตอนเน็ตล่มต้องได้ id ทันที และ int ที่ auto-increment จะชนกันข้ามร้าน

---

## 5. DDL เต็ม

> เขียนเป็น SQL ตรง ๆ เพื่อให้เห็นภาพ — ตอน implement ให้ทำเป็น **TypeORM migration**
> (`npm run migration:generate`) ไม่ใช่ `synchronize: true` (ห้ามใช้ใน production เด็ดขาด)

### 5.1 ตารางระบบ (ใหม่ทั้งหมด)

```sql
-- ร้านค้าแต่ละร้าน = 1 tenant = 1 เจ้าของอิสระ (ไม่ใช่แฟรนไชส์เดียวกัน)
-- 1 ร้านมีเครื่องขาย (role='pos') ได้ไม่เกิน 1 เครื่อง แต่เครื่อง backoffice มีกี่เครื่องก็ได้ (ADR-0004)
-- ดูเหตุผลที่ 03_ARCHITECTURE.md §5
CREATE TABLE tenants (
  id            UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  code          TEXT NOT NULL UNIQUE,           -- 'srisurart'
  shop_name     TEXT NOT NULL,                  -- 'ศรีสุรัตน์อะไหล่ยนต์'
  shop_name_en  TEXT NOT NULL DEFAULT '',
  plan          TEXT NOT NULL DEFAULT 'basic'   -- โควตา rate limit ต่อ tenant (ADR-0006): 'basic' = โควตาปกติ,
                CHECK (plan IN ('basic','demo','loadtest')),  -- 'demo' = ร้านสาธิต, 'loadtest' = ไม่จำกัด ใช้ตอนทำ k6
  status        TEXT NOT NULL DEFAULT 'active'
                CHECK (status IN ('active','suspended','closed')),  -- (ADR-0003) บังคับที่ TenantGuard ไม่ใช่ใน RLS predicate — ดู §8
  timezone      TEXT NOT NULL DEFAULT 'Asia/Bangkok',  -- (ADR-0003) shifts.date_str และรายงานรายวันทุกใบขึ้นกับค่านี้ — เฟส 1 โค้ดสมมติเวลาไทยได้
  created_at    TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- platform admin ของทีมเราเอง — ไม่ใช่ผู้ใช้ของร้านไหน จึงไม่มี tenant_id (ADR-0002)
-- login ผ่าน POST /platform/auth/token → JWT aud:"platform" (ไม่มี tid) คนละ realm กับ users
-- ต่อ DB ด้วย role ที่ BYPASSRLS และต้องเป็น DataSource คนละตัวจาก traffic ปกติของ /api/* (ADR-0002)
CREATE TABLE platform_admins (
  id            UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  username      TEXT NOT NULL UNIQUE,
  password_hash TEXT NOT NULL,                  -- argon2id
  display_name  TEXT NOT NULL,
  is_active     BOOLEAN NOT NULL DEFAULT TRUE,
  created_at    TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- พนักงาน (JWT subject) — 1 user ผูก tenant เดียวเสมอ ห้ามมี user ข้าม tenant (คนละเจ้าของกันจริง)
CREATE TABLE users (
  tenant_id     UUID NOT NULL REFERENCES tenants(id) ON DELETE CASCADE,
  id            UUID NOT NULL DEFAULT gen_random_uuid(),
  username      TEXT NOT NULL,
  password_hash TEXT NOT NULL,                  -- argon2id
  display_name  TEXT NOT NULL,
  role          TEXT NOT NULL CHECK (role = 'owner'),  -- (#240 E1/E2/F9, migration …3001) เหลือ role เดียว — เดิม owner/manager/cashier
  -- pin_hash ถูกลบแล้ว (#240 E3, migration …3001): void ออนไลน์ใช้แค่เหตุผล ไม่ใช้ PIN
  is_active     BOOLEAN NOT NULL DEFAULT TRUE,
  created_at    TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id, id),
  UNIQUE (tenant_id, username)
);
-- user ที่ active ได้ 1 คนต่อร้าน (08 §3, migration …3001)
CREATE UNIQUE INDEX uq_users_one_active ON users (tenant_id) WHERE is_active;

-- เครื่องของร้าน (ใช้ตอน sync + ออกเลขเอกสารไม่ให้ชน) — แบ่งด้วย role ไม่ใช่นับจำนวนเครื่อง (ADR-0004)
-- เส้นแบ่งคือ "แตะลิ้นชักไหม" ไม่ใช่ "แตะสต็อกไหม": role='pos' เท่านั้นที่ขาย/รับคืน/เปิดปิดกะ/
-- พักบิล/ออกเลขใบเสร็จได้ (ร้านละไม่เกิน 1 เครื่องที่ยัง active — บังคับด้วย index ด้านล่าง)
-- role='backoffice' แตะสต็อก/สินค้า/รายงานได้ปกติ แต่แตะเงิน/บิลไม่ได้ และมีกี่เครื่องก็ได้
CREATE TABLE devices (
  tenant_id     UUID NOT NULL,
  id            UUID NOT NULL,                  -- server-generated ตอน POST /devices (ADR-0004 "การผูกเครื่อง") — ไม่รับจาก client
  label         TEXT NOT NULL,                  -- 'เคาน์เตอร์หน้าร้าน'
  device_no     SMALLINT NOT NULL CHECK (device_no BETWEEN 1 AND 99),  -- prefix เลขเอกสาร (ซีโร่แพด 2 หลัก, ADR-0007) — server กำหนดเลขถัดไปที่ไม่เคยใช้ ห้ามใช้ซ้ำแม้เครื่องเดิม retire แล้ว
  role          TEXT NOT NULL DEFAULT 'backoffice'
                CHECK (role IN ('pos','backoffice')),  -- (ADR-0004)
  retired_at    TIMESTAMPTZ,                    -- (ADR-0004) เครื่องแทนที่ต้องปลดตรงนี้ก่อน แล้วสร้างเครื่องใหม่ด้วย device_no ใหม่เสมอ ห้ามใช้ซ้ำ ไม่งั้นชุดเลขใบเสร็จชน · /auth/refresh ต้องเช็คคอลัมน์นี้ (ADR-0009)
  enrol_code_hash  TEXT,                        -- (ADR-0004) hash ของ enrolment code ใช้ครั้งเดียว — ล้างเป็น NULL เมื่อ POST /auth/device สำเร็จ
  enrol_expires_at TIMESTAMPTZ,                 -- (ADR-0004) อายุของ code (เสนอ 15 นาที)
  token_hash    TEXT,                           -- (ADR-0004) hash ของ device token ที่ browser ถือ — JWT claim did/drole มาจากการ resolve token นี้เท่านั้น
  last_pull_seq BIGINT NOT NULL DEFAULT 0,      -- เดิมเป็น cursor ของ change_log — ไม่มีใครใช้แล้ว (change_log ไม่สร้าง, pull ใช้ keyset ตาม ADR-0010)
  last_seen_at  TIMESTAMPTZ,
  unsynced_ops         INT NOT NULL DEFAULT 0,  -- (migration …3003) จำนวน op ที่ค้างใน outbox ตามที่เครื่องรายงานล่าสุด
  unsynced_reported_at TIMESTAMPTZ,             -- (migration …3003) เวลาที่เครื่องรายงานค่าข้างบน
  PRIMARY KEY (tenant_id, id),
  UNIQUE (tenant_id, device_no),
  UNIQUE (token_hash)                           -- token ต้อง lookup ได้โดยไม่รู้ tenant (ตอน POST /auth/token)
);

-- ร้านหนึ่งมีเครื่องขายที่ยังใช้งานอยู่ได้ไม่เกิน 1 เครื่อง — บังคับที่ฐานข้อมูล (ADR-0004)
CREATE UNIQUE INDEX one_pos_per_tenant ON devices (tenant_id)
  WHERE role = 'pos' AND retired_at IS NULL;

-- กัน request ซ้ำ (โทรศัพท์กดซ้ำ / retry ตอนเน็ตกระตุก)
CREATE TABLE idempotency_keys (
  tenant_id     UUID NOT NULL,
  key           TEXT NOT NULL,                  -- ค่าจาก header Idempotency-Key
  endpoint      TEXT NOT NULL,
  request_hash  TEXT NOT NULL,                  -- sha256 ของ body — กันเอา key เดิมยิง body ใหม่
  status        TEXT NOT NULL CHECK (status IN ('in_progress','done','failed')),
  response_code INT,
  response_body JSONB,
  created_at    TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id, key)
);
CREATE INDEX idx_idem_created ON idempotency_keys (created_at);  -- ใช้ลบของเก่า (>24h)

-- ⛔ ไม่สร้าง — เคาะ 2026-09-15 (#191, ถอย cursor 30 วินาที): pull ของเฟส 2 ใช้ keyset ?updatedSince=&afterId= (ADR-0010) แทน
--    เก็บ DDL ไว้เป็นประวัติเท่านั้น (เดิม: "เฟส 2 เท่านั้น — มีบั๊ก cursor ที่ต้องแก้ก่อน ดูกล่องใต้ตาราง")
-- log การเปลี่ยนแปลงสำหรับ sync แบบ pull
CREATE TABLE change_log (
  server_seq    BIGSERIAL PRIMARY KEY,
  tenant_id     UUID NOT NULL,
  entity        TEXT NOT NULL,                  -- 'products' | 'sales' | ...
  entity_id     UUID NOT NULL,
  op            TEXT NOT NULL CHECK (op IN ('insert','update','delete')),
  payload       JSONB,
  origin_device TEXT,                           -- กันส่งกลับไปหาเครื่องที่เป็นคนสร้างเอง
  changed_at    TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX idx_changelog_pull ON change_log (tenant_id, server_seq);

-- ⚠️ ใครออกเลขขึ้นกับเฟสและบทบาทเครื่อง (ADR-0007 แก้ 2026-09-04 — ดู §7.2):
--   เฟส 1: server ออกทุกเลขจากตารางนี้ (UPDATE … RETURNING ใต้ row lock ใน transaction เดียวกับบิล)
--   เฟส 2: เครื่อง pos ออก receipt/cn เองจาก counter ใน Drift แล้วตารางนี้เป็น high-water mark
--          ส่วน po/quote/cp ยังให้ server ออกจากตารางนี้ตลอด (เครื่อง backoffice ออนไลน์เสมอ)
CREATE TABLE doc_counters (
  tenant_id     UUID NOT NULL,
  device_id     UUID NOT NULL,                  -- ⭐ ขาดไม่ได้ ไม่งั้นสองเครื่องเขียนทับกัน
  doc_type      TEXT NOT NULL CHECK (doc_type IN ('receipt','po','quote','cn','cp')),  -- 'cp' = ใบรับชำระเครดิตช่าง (เพิ่ม ADR-0007)
  period        TEXT NOT NULL,                  -- '2569-08'  (รีเซ็ตรายเดือน)
  last_no       INT  NOT NULL DEFAULT 0 CHECK (last_no <= 9999),  -- เลขสูงสุดที่เห็นจากเครื่องนี้ — เกิน 9999 ต้อง error ชัด ๆ ไม่วนกลับ 0001
  PRIMARY KEY (tenant_id, device_id, doc_type, period)
);

-- audit (PDPA + สืบสวนเวลาเงินไม่ตรง)
CREATE TABLE audit_log (
  tenant_id     UUID NOT NULL,                  -- ร้านที่ถูกแตะ — แถวจาก /platform/* ก็ต้องใส่ (ร้านที่ admin แตะ)
  id            BIGSERIAL,
  user_id       UUID,                           -- actor ฝั่งร้าน (users) — NULL เมื่อ actor เป็น platform admin
  platform_admin_id UUID REFERENCES platform_admins (id),  -- (ADR-0002, เพิ่ม 2026-09-04) actor ฝั่ง admin plane — user_id ใส่ admin ไม่ได้เพราะเป็น UUID ของ users ในร้าน
  device_id     UUID,
  action        TEXT NOT NULL,                  -- 'sale.void' | 'product.price_change' | 'backup.import'
  entity        TEXT,
  entity_id     UUID,
  before        JSONB,
  after         JSONB,
  ip            INET,
  created_at    TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id, id),                  -- (#2 กติกาข้อ 2) PK ขึ้นต้นด้วย tenant_id เหมือนทุกตาราง
  -- ต้องรู้ว่าใครทำ ยกเว้น job ของระบบ / เหตุการณ์ของเครื่องหรือการล็อกอิน (ขยายใน migration …002)
  CHECK (user_id IS NOT NULL OR platform_admin_id IS NOT NULL
         OR action LIKE 'system.%' OR action LIKE 'device.%' OR action LIKE 'auth.%')
);
CREATE INDEX idx_audit_tenant_time ON audit_log (tenant_id, created_at DESC);
```

**การแก้ไขเรื่องเงินที่ลง `audit_log` (2026-12-29)** — ทรานแซกชันเดียวกับการแก้ ใส่ user + device เสมอ และเฉพาะเมื่อค่าเปลี่ยนจริง:

| `action` | เมื่อ | `before` → `after` |
|---|---|---|
| `product.price_change` | ราคาหรือต้นทุนเปลี่ยนจากหน้าแก้ไขสินค้า | `price` / `cost` เฉพาะตัวที่เปลี่ยน |
| `product.delete` · `customer.delete` · `mechanic.delete` | ลบสำเร็จครั้งแรก | สินค้า: ราคา ต้นทุน สต็อก · คน: ไม่มี (มีแค่ id) |
| `return.create` | รับคืน | เลข CN, บิล, ยอดคืน, วิธีคืน, กะ, บิลถูก void ไหม |
| `mechanic.credit_limit` | ตั้งหรือแก้วงเงิน | วงเงินเก่า → ใหม่ |
| `mechanic.credit_payment` · `…_overpayment` | รับชำระหนี้ (เกินยอดค้างใช้ชื่อหลัง) | เลข CP, ยอด, หนี้ก่อนและหลัง |
| `drawer.entry` | เงินเข้า/ออกลิ้นชัก | กะ, ประเภท, ยอด |
| `settings.update` | `taxRate` `taxId` `branchNo` | เฉพาะตัวที่เปลี่ยน |

🔴 **ห้ามใส่ชื่อ เบอร์โทร หรือข้อความที่พิมพ์เอง** (เหตุผลคืนของ, note ของลิ้นชัก): แถวใน `audit_log` ลบไม่ได้ · ข้อความอยู่ในแถวของเอกสารนั้นแล้ว ·
การขายไม่ลงแถว เพราะบิลบอกคนขายและเครื่องอยู่แล้ว · PO รับของ, ปรับสต็อก, void มีแถวอยู่เดิม

> ### ⚠️ `change_log` มีบั๊ก cursor ที่ต้องรู้ก่อนใช้
> `BIGSERIAL` จ่ายเลข **ตอน INSERT ไม่ใช่ตอน COMMIT** — transaction ที่ได้ `server_seq = 100`
> อาจ commit **ทีหลัง** ตัวที่ได้ 101 ดังนั้นเครื่องที่ pull ไปถึง 101 แล้วขอ `> 101`
> จะ **ข้ามแถว 100 ไปถาวร** = ข้อมูลหายเงียบ ๆ โดยไม่มี error
>
> ทางแก้ 2 แบบ: (ก) ใช้ commit-timestamp / `xmin` snapshot แบบ Debezium
> (ข) ง่ายกว่าสำหรับทีมนักศึกษา — pull เฉพาะแถวที่ `changed_at < now() - interval '5 seconds'`
> (ยอมรับ latency 5 วิ แลกกับความถูกต้อง)
>
> **แต่ทางที่ดีที่สุดคือ: เฟส 1 อย่าเพิ่งสร้างตารางนี้เลย** ยังไม่มีใครเรียกใช้

```sql

-- ค่าคงที่/เวอร์ชันข้อมูลของแต่ละร้าน (แทน AppMeta เดิม)
CREATE TABLE tenant_meta (
  tenant_id     UUID NOT NULL,
  key           TEXT NOT NULL,
  value         TEXT NOT NULL,
  PRIMARY KEY (tenant_id, key)
);
```

### 5.2 Catalog & Stock

```sql
CREATE TABLE categories (
  tenant_id  UUID NOT NULL REFERENCES tenants(id) ON DELETE CASCADE,
  name       TEXT NOT NULL,
  position   INT  NOT NULL,        -- ลำดับสี palette — ห้ามเรียงใหม่มั่ว สีจะสลับทั้งแอป
  PRIMARY KEY (tenant_id, name)
);

CREATE TABLE products (
  tenant_id  UUID NOT NULL REFERENCES tenants(id) ON DELETE CASCADE,
  id         UUID NOT NULL,
  part_no    TEXT NOT NULL,
  name       TEXT NOT NULL,
  name_th    TEXT NOT NULL,
  category   TEXT NOT NULL,
  brand      TEXT NOT NULL,
  price      NUMERIC(12,2) NOT NULL CHECK (price >= 0),
  cost       NUMERIC(12,2) NOT NULL CHECK (cost  >= 0),
  stock      INT  NOT NULL CHECK (stock >= 0),      -- ⚠️ ดู §7.1 เรื่อง strict stock
  min_stock  INT  NOT NULL DEFAULT 0,
  compat     TEXT,                                   -- รุ่นรถที่ใส่ได้ (ค้นด้วย pg_trgm)
  image_key  TEXT CHECK (image_key IS NULL OR image_key ~ '^[0-9a-f]{32}$'),  -- (migration 1788652805100, 2026-10-10) hash ของรูป — ดู §5.8
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  deleted_at TIMESTAMPTZ,                            -- soft delete (จำเป็นสำหรับ sync)
  -- ⚠️ ห้ามใส่ FK ไป categories — ของเดิม "ลบหมวด" ไม่แตะ products.category
  --    สินค้าที่หมวดกำพร้าเป็น orphan by design และ catColor() มี hash fallback รองรับแล้ว
  -- ⚠️ ไม่มี inline UNIQUE (tenant_id, part_no) — ใช้ partial unique index ด้านล่างแทน
  PRIMARY KEY (tenant_id, id)
);
-- partial unique: สินค้าที่ถูก soft delete ไปแล้ว ต้องไม่กันไม่ให้เอา part_no เดิมมาใช้ใหม่
CREATE UNIQUE INDEX uq_products_partno ON products (tenant_id, part_no) WHERE deleted_at IS NULL;
CREATE INDEX idx_products_cat   ON products (tenant_id, category) WHERE deleted_at IS NULL;
CREATE INDEX idx_products_low   ON products (tenant_id) WHERE stock <= min_stock AND deleted_at IS NULL;
CREATE INDEX idx_products_sync  ON products (tenant_id, updated_at ASC, id ASC);  -- (migration 1788652804300 แทน idx_products_updat (tenant_id, updated_at), #417)
-- รหัสอะไหล่ห้ามซ้ำแบบไม่สนตัวพิมพ์ (db.js addProduct, migration 1788652800007) —
-- เป็นตัวบังคับจริงของ "part_no ซ้ำ" · uq_products_partno ข้างบนยังอยู่แต่ถูกครอบโดยตัวนี้
CREATE UNIQUE INDEX uq_products_partno_ci ON products (tenant_id, lower(part_no)) WHERE deleted_at IS NULL;
-- ค้นหาชื่อไทย/อังกฤษ/เบอร์อะไหล่/รุ่นรถ ในช่องเดียว (หน้า Checkout + Vehicle Search)
-- ⚠️ ต้องใช้ pg_trgm ไม่ใช่ to_tsvector — เหตุผลใต้บล็อกนี้
CREATE EXTENSION IF NOT EXISTS pg_trgm;
CREATE INDEX idx_products_search ON products USING GIN (
  lower(part_no || ' ' || name || ' ' || name_th || ' ' || COALESCE(compat,'')) gin_trgm_ops
);
-- ⚠️ คำถามออกแบบที่ยังเปิด (#16, 2026-09-14): ใต้ RLS (role `pos_app`) planner ไม่ใช้ index นี้กับ LIKE เพราะ `textlike` ไม่ใช่ LEAKPROOF — ค้นหาจริงเป็น tenant index + filter (e2e `catalogue.e2e-spec.ts` ปักไว้ทั้งสองแผน)
-- ⚠️ `GET /products?updatedSince=&afterId=` เป็น keyset cursor ความละเอียด **ไมโครวินาที** — ห้ามตัดเหลือมิลลิวินาที
--    (แถวที่บิลเดียวกัน stamp ด้วย now() เดียวกันจะถูกข้ามหรือส่งซ้ำ)

> ### ⚠️ ทำไมไม่ใช้ full-text (`to_tsvector`) กับภาษาไทย
> ภาษาไทย**ไม่มีช่องว่างระหว่างคำ** — parser มาตรฐานของ PostgreSQL จะมอง `"ผ้าเบรกหน้า"`
> เป็น token เดียว พนักงานพิมพ์ `"เบรก"` แล้ว**จะไม่เจอ** ทั้งที่ทุกวันนี้เจอ
> (แอปปัจจุบันใช้ substring filter ใน Dart จึงเจอเสมอ)
> → ใช้ **`pg_trgm` + `ILIKE '%…%'`** แทน ซึ่งเร็วพอสำหรับสินค้าหลักหมื่นชิ้น
> ถ้าอยากได้ full-text จริงต้องลง Thai word-segmentation dictionary เพิ่ม (เกินความจำเป็นตอนนี้)

CREATE TABLE suppliers (
  tenant_id  UUID NOT NULL,
  id         UUID NOT NULL,
  product_id UUID NOT NULL,
  name       TEXT NOT NULL,
  unit_cost  NUMERIC(12,2) NOT NULL,
  freight    NUMERIC(12,2) NOT NULL DEFAULT 0,
  PRIMARY KEY (tenant_id, id),
  FOREIGN KEY (tenant_id, product_id) REFERENCES products (tenant_id, id) ON DELETE CASCADE
);
CREATE INDEX idx_suppliers_product ON suppliers (tenant_id, product_id);

-- ประวัติสต็อกทุกการเคลื่อนไหว = ledger, append-only ห้าม UPDATE/DELETE
CREATE TABLE movements (
  tenant_id   UUID NOT NULL,
  id          UUID NOT NULL,
  product_id  UUID NOT NULL,
  part_no     TEXT NOT NULL,
  name        TEXT NOT NULL,
  delta       INT  NOT NULL,      -- ลบ = ขายออก, บวก = รับเข้า
  type        TEXT NOT NULL       -- 6 ค่า (migration …003 เพิ่ม 'void'):
              CHECK (type IN ('sale','return','void','receive','adjustment-in','adjustment-out')),
                                  --    'receive' (รับของเข้า PO) · 'adjustment-in' / 'adjustment-out' (ปรับสต็อกมือ)
                                  --    'sale' / 'return' / 'void' — server เขียน ไม่ได้ port มาจาก Dart (ดูกล่องเตือนใต้ DDL)
  note        TEXT,
  stock_after INT  NOT NULL,
  ref_id      UUID,               -- ⭐ เพิ่มใหม่: sale_id / return_id / po_id ที่ทำให้เกิดแถวนี้
  date        TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id, id),
  FOREIGN KEY (tenant_id, product_id) REFERENCES products (tenant_id, id)
);
CREATE INDEX idx_movements_product ON movements (tenant_id, product_id, date DESC);
-- กัน replay/retry เขียนซ้ำ — partial เพราะแถว adjustment เก่าที่ import มาไม่มี ref_id
CREATE UNIQUE INDEX uq_movements_ref ON movements (tenant_id, type, ref_id, product_id)
  WHERE ref_id IS NOT NULL;
-- pos_app ได้สิทธิ์แค่ SELECT, INSERT บนตารางนี้ (migration …001) — append-only บังคับด้วย GRANT
```

> **⭐ `movements.ref_id` เป็นคอลัมน์ใหม่ที่แอปเดิมไม่มี** — แนะนำให้ใส่ เพราะเวลาสต็อกไม่ตรง
> ตอนนี้ไล่กลับไปหาบิลต้นทางไม่ได้เลย ต้องเดาจากเวลา

> ### ⚠️ เรื่อง `movements` ที่ต้องรู้ก่อน implement
> **ฝั่ง Dart (แอปเดิม) การขายและการรับคืน *ไม่* เขียน `movements` เลย** — `saveSale()` และ `createReturn()`
> แตะแค่ `products.stock` ตรง ๆ (ตรวจแล้วใน `sales_repository.dart` / `returns_repository.dart`)
> ค่าที่ Drift เขียนมีแค่ `'receive'` (รับของ PO) และ `'adjustment-in'` / `'adjustment-out'` (ปรับมือ)
>
> การที่ server เขียน `type='sale'` / `'return'` / `'void'` จึงเป็น **พฤติกรรมใหม่ ไม่ใช่การ port** — ดีสำหรับการตรวจสอบ
> และมีตัวกันสามอย่าง:
> 1. **ให้ server เป็นคนเขียน `movements` เท่านั้น** ห้ามให้ client เขียนแล้ว push ขึ้นมา
>    ไม่งั้น 1 บิลจะได้ movement 2 แถว (ของเครื่อง + ของ server) และ `stock_after` จากเครื่องออฟไลน์ไม่มีความหมาย
> 2. กันซ้ำด้วย `uq_movements_ref` (partial `WHERE ref_id IS NOT NULL`) — ทำให้ replay/retry ปลอดภัย
>    ผลข้างเคียง: part_no เดียวกันหลายบรรทัดใน PO เดียว → เขียน `movements` แถวเดียวต่อสินค้า (`02 §3.3`)
> 3. ตอน migrate ต้อง map ค่า type เดิมให้ครบ อย่าเผลอเขียน `'po'` / `'adjust'` ตามที่คนมักเดา (CHECK จะปฏิเสธ)

### 5.3 People & Credit

```sql
CREATE TABLE customers (
  tenant_id   UUID NOT NULL,
  id          UUID NOT NULL,
  code        TEXT NOT NULL,                    -- 'CUS001' auto
  name        TEXT NOT NULL,
  name_th     TEXT NOT NULL,
  phone       TEXT,
  address     TEXT,
  points      INT NOT NULL DEFAULT 0 CHECK (points >= 0),
  total_spend NUMERIC(14,2) NOT NULL DEFAULT 0,
  created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at  TIMESTAMPTZ NOT NULL DEFAULT now(),   -- ⭐ ต้องมีสำหรับ sync
  deleted_at  TIMESTAMPTZ,
  PRIMARY KEY (tenant_id, id),
  UNIQUE (tenant_id, code)
);
CREATE INDEX idx_customers_phone ON customers (tenant_id, phone);
-- keyset pull ?updatedSince=&afterId= (ADR-0010, migration …4000)
CREATE INDEX idx_customers_sync  ON customers (tenant_id, updated_at ASC, id ASC);

CREATE TABLE mechanics (
  tenant_id      UUID NOT NULL,
  id             UUID NOT NULL,
  code           TEXT NOT NULL,                 -- 'M001' auto
  name           TEXT NOT NULL,
  name_th        TEXT,
  nickname       TEXT,
  shop_name      TEXT,
  phone          TEXT,
  note           TEXT,
  credit_limit   NUMERIC(14,2) NOT NULL DEFAULT 0,
  credit_balance NUMERIC(14,2) NOT NULL DEFAULT 0 CHECK (credit_balance >= 0),
  total_sales    NUMERIC(14,2) NOT NULL DEFAULT 0,
  total_credit   NUMERIC(14,2) NOT NULL DEFAULT 0,  -- legacy (JS totalCredit); never written by the server (#11)
  total_discount NUMERIC(14,2) NOT NULL DEFAULT 0,
  total_markup   NUMERIC(14,2) NOT NULL DEFAULT 0,
  created_at     TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at     TIMESTAMPTZ NOT NULL DEFAULT now(),   -- ⭐
  deleted_at     TIMESTAMPTZ,
  PRIMARY KEY (tenant_id, id),
  UNIQUE (tenant_id, code)
);
CREATE INDEX idx_mechanics_sync ON mechanics (tenant_id, updated_at ASC, id ASC);  -- (migration …4000)

CREATE TABLE credit_payments (
  tenant_id      UUID NOT NULL,
  id             UUID NOT NULL,
  receipt_no     TEXT NOT NULL,
  mechanic_id    UUID NOT NULL,
  amount         NUMERIC(14,2) NOT NULL CHECK (amount > 0),
  payment_method TEXT,              -- 'เงินสด' | 'โอน/QR' (#24, migration …005)
                                    -- nullable เพราะแถวที่ import มาจากแอปเก่าอาจไม่มี;
                                    -- ห้าม DEFAULT 'เงินสด' — เท่ากับประกาศว่าทุกแถวเก่า
                                    -- เป็นเงินสด แล้วรายงานปิดร้านจะขาดทุกวัน
                                    -- endpoint บังคับให้ส่งเสมอ (parseCreateCreditPayment)
  shift_id       UUID,              -- #24: แสตมป์เดียวกับ sales/returns — รายงานปิดร้าน
                                    -- คิดจาก shift_id ไม่ใช่ช่วงเวลา · null = ไม่ได้เปิดลิ้นชัก
                                    -- ตั้งใจไม่มี FK: แสตมป์เป็น report key และการจ่ายต้องไม่เขียนไม่ได้
                                    -- เพราะแถวลิ้นชักถูก archive ไปแล้ว (เหตุผลเดียวกับ sales.shift_id)
  note           TEXT,
  date           TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id, id),
  FOREIGN KEY (tenant_id, mechanic_id) REFERENCES mechanics (tenant_id, id),
  UNIQUE (tenant_id, receipt_no)
);
CREATE INDEX idx_creditpay_mech  ON credit_payments (tenant_id, mechanic_id, date DESC);
CREATE INDEX idx_creditpay_shift ON credit_payments (tenant_id, shift_id);
```

### 5.4 Sales & Returns

```sql
CREATE TABLE sales (
  tenant_id      UUID NOT NULL,
  id             UUID NOT NULL,
  receipt_no     TEXT NOT NULL,
  subtotal       NUMERIC(12,2) NOT NULL,
  discount       NUMERIC(12,2) NOT NULL DEFAULT 0,
  total          NUMERIC(12,2) NOT NULL,
  payment_method TEXT NOT NULL,     -- 'เงินสด' | 'โอน/QR' | 'เครดิตช่าง' — เคยเขียนผิดไว้เป็น 4
                                     -- ค่า ('โอน' ขาด /QR, แถม 'บัตร' ที่ไม่เคยมีอยู่จริง);
                                     -- checkout_screen.dart:2355 คือโค้ดเดียวที่สร้างบิล จึงเป็น
                                     -- source of truth ไม่ใช่คอมเมนต์นี้ — sales.dto.ts บังคับ
                                     -- whitelist นี้ที่ DTO แล้ว (2026-09-10)
  customer_id    UUID,
  customer_name  TEXT,              -- denormalize ไว้ตั้งใจ: ใบเสร็จเก่าต้องไม่เปลี่ยนตามชื่อที่แก้ทีหลัง
  mechanic_id    UUID,
  mechanic_name  TEXT,
  mechanic_delta NUMERIC(12,2),     -- ส่วนลด(-)/บวกเพิ่ม(+) ที่ช่างทำ
  points_granted INT NOT NULL DEFAULT 0,
  date           TIMESTAMPTZ NOT NULL DEFAULT now(),
  voided         BOOLEAN NOT NULL DEFAULT FALSE,
  voided_at      TIMESTAMPTZ,
  void_reason    TEXT,              -- (08 §2, migration …3003) void ออนไลน์ = เหตุผลอย่างเดียว ไม่ใช้ PIN
  sold_offline   BOOLEAN NOT NULL DEFAULT FALSE,  -- (migration …3003) บิลที่มาทาง POST /sync/push
  shift_id       UUID,              -- ⭐ เพิ่มใหม่: ผูกบิลกับรอบขาย (ดู §7.5) — ตั้งใจไม่มี FK (report key)
  user_id        UUID,              -- ⭐ ใครขาย
  device_id      UUID,              -- ⭐ ขายจากเครื่องไหน
  PRIMARY KEY (tenant_id, id),
  UNIQUE (tenant_id, receipt_no),
  FOREIGN KEY (tenant_id, customer_id) REFERENCES customers (tenant_id, id),
  FOREIGN KEY (tenant_id, mechanic_id) REFERENCES mechanics (tenant_id, id)
);
CREATE INDEX idx_sales_date     ON sales (tenant_id, date DESC);
CREATE INDEX idx_sales_customer ON sales (tenant_id, customer_id, date DESC);
CREATE INDEX idx_sales_mechanic ON sales (tenant_id, mechanic_id, date DESC);
CREATE INDEX idx_sales_shift    ON sales (tenant_id, shift_id);

CREATE TABLE sale_items (
  tenant_id  UUID NOT NULL,
  sale_id    UUID NOT NULL,
  line_no    INT  NOT NULL,
  product_id UUID NOT NULL,
  part_no    TEXT,
  name       TEXT NOT NULL,
  name_th    TEXT,
  qty        INT  NOT NULL CHECK (qty > 0),
  price      NUMERIC(12,2) NOT NULL,
  cost_at_sale NUMERIC(12,2),      -- (ADR-0008) snapshot products.cost ณ วินาทีที่ saveSale ตัดสต็อก — บิลที่ import มาก่อนขึ้นระบบเป็น NULL ห้าม backfill (ยกเว้นไฟล์ JS ที่มี cost บนบรรทัดอยู่แล้ว)
  PRIMARY KEY (tenant_id, sale_id, line_no),
  FOREIGN KEY (tenant_id, sale_id) REFERENCES sales (tenant_id, id) ON DELETE CASCADE
);
CREATE INDEX idx_saleitems_product ON sale_items (tenant_id, product_id);

CREATE TABLE returns (
  tenant_id       UUID NOT NULL,
  id              UUID NOT NULL,
  cn_no           TEXT NOT NULL,          -- credit note no.
  sale_id         UUID NOT NULL,
  receipt_no      TEXT NOT NULL,
  refund_subtotal NUMERIC(12,2) NOT NULL,
  refund_discount NUMERIC(12,2) NOT NULL,
  refund_total    NUMERIC(12,2) NOT NULL,
  refund_method   TEXT NOT NULL,          -- 'เงินสด' | 'หักจากเครดิต' | 'โอน'
  reason          TEXT NOT NULL DEFAULT '',
  customer_id     UUID,
  mechanic_id     UUID,
  mechanic_name   TEXT,
  date            TIMESTAMPTZ NOT NULL DEFAULT now(),
  shift_id        UUID,                   -- ⭐
  PRIMARY KEY (tenant_id, id),
  UNIQUE (tenant_id, cn_no),
  FOREIGN KEY (tenant_id, sale_id) REFERENCES sales (tenant_id, id)
);
CREATE INDEX idx_returns_sale ON returns (tenant_id, sale_id);
CREATE INDEX idx_returns_date ON returns (tenant_id, date DESC);
CREATE INDEX idx_returns_shift ON returns (tenant_id, shift_id); -- #30: รายงานปิดร้านรวมยอดคืนเงินสดของกะเดียว

CREATE TABLE return_items (
  tenant_id    UUID NOT NULL,
  return_id    UUID NOT NULL,
  line_no      INT  NOT NULL,
  product_id   UUID NOT NULL,
  name         TEXT NOT NULL,
  qty          INT  NOT NULL CHECK (qty > 0),
  price        NUMERIC(12,2) NOT NULL,  -- ต้องตรงกับราคาที่ sale_items ของบิลแม่ขายจริง (#22 — server เป็นคนตรวจ ไม่เชื่อราคาจาก client)
  original_qty INT,
  cost_at_sale NUMERIC(12,2),        -- (ADR-0008) copy จาก sale_items.cost_at_sale ของบรรทัดแม่ — ห้ามอ่าน products.cost ซ้ำ (#22, migration 1788652800004)
  PRIMARY KEY (tenant_id, return_id, line_no),
  FOREIGN KEY (tenant_id, return_id) REFERENCES returns (tenant_id, id) ON DELETE CASCADE
);
```

### 5.5 Purchasing, Quotes, Parked

```sql
CREATE TABLE purchase_orders (
  tenant_id    UUID NOT NULL,
  id           UUID NOT NULL,
  po_no        TEXT NOT NULL,
  supplier     TEXT NOT NULL,
  status       TEXT NOT NULL DEFAULT 'open'
               CHECK (status IN ('open','received','cancelled')),
  created_at   TIMESTAMPTZ NOT NULL DEFAULT now(),
  received_at  TIMESTAMPTZ,
  cancelled_at TIMESTAMPTZ,
  PRIMARY KEY (tenant_id, id),
  UNIQUE (tenant_id, po_no)
);
CREATE INDEX idx_po_status ON purchase_orders (tenant_id, status, created_at DESC);

CREATE TABLE po_items (
  tenant_id UUID NOT NULL,
  po_id     UUID NOT NULL,
  line_no   INT  NOT NULL,
  part_no   TEXT NOT NULL,     -- match กับ products.part_no ตอนรับของ (อาจไม่เจอ → คืน unmatched)
  name      TEXT NOT NULL,
  qty       INT  NOT NULL CHECK (qty > 0),
  cost      NUMERIC(12,2) NOT NULL CHECK (cost >= 0),  -- 0 ได้ (ของแถม) → §7.4 fallback ใช้ทุนเดิม
  PRIMARY KEY (tenant_id, po_id, line_no),
  FOREIGN KEY (tenant_id, po_id) REFERENCES purchase_orders (tenant_id, id) ON DELETE CASCADE
);

CREATE TABLE quotes (
  tenant_id      UUID NOT NULL,
  id             UUID NOT NULL,
  quote_no       TEXT NOT NULL,
  status         TEXT NOT NULL DEFAULT 'open'
                 CHECK (status IN ('open','converted','expired','cancelled')),
  date           TIMESTAMPTZ NOT NULL DEFAULT now(),
  valid_until    TIMESTAMPTZ NOT NULL,
  converted_at   TIMESTAMPTZ,
  converted_sale_id UUID,               -- ⭐ เพิ่มใหม่: ใบเสนอราคานี้กลายเป็นบิลไหน
  subtotal       NUMERIC(12,2),
  discount       NUMERIC(12,2),
  total          NUMERIC(12,2),
  customer_name  TEXT,
  customer_phone TEXT,
  notes          TEXT,
  valid_days     INT,
  PRIMARY KEY (tenant_id, id),
  UNIQUE (tenant_id, quote_no)
);
CREATE INDEX idx_quotes_status ON quotes (tenant_id, status, date DESC);

CREATE TABLE quote_items (
  tenant_id  UUID NOT NULL,
  quote_id   UUID NOT NULL,
  line_no    INT  NOT NULL,
  product_id UUID,                      -- NULL ได้ = สินค้าที่ยังไม่มีในระบบ
  name       TEXT NOT NULL,
  qty        INT  NOT NULL CHECK (qty > 0),
  price      NUMERIC(12,2) NOT NULL,
  PRIMARY KEY (tenant_id, quote_id, line_no),
  FOREIGN KEY (tenant_id, quote_id) REFERENCES quotes (tenant_id, id) ON DELETE CASCADE
);

-- บิลพัก: ไม่แตะสต็อกเด็ดขาด
CREATE TABLE parked_sales (
  tenant_id UUID NOT NULL,
  id        UUID NOT NULL,
  parked_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  device_id UUID,
  payload   JSONB NOT NULL,             -- { items, customerId, mechanicId, discount, ... }
  PRIMARY KEY (tenant_id, id)
);
```

### 5.6 Cash / Shift

```sql
CREATE TABLE shifts (
  tenant_id     UUID NOT NULL,
  id            UUID NOT NULL,
  date_str      TEXT NOT NULL,          -- 'yyyy-MM-dd' ตามเวลาไทย
  starting_cash NUMERIC(12,2) NOT NULL,
  opened_at     TIMESTAMPTZ NOT NULL,
  closed_at     TIMESTAMPTZ,
  physical_cash NUMERIC(12,2),          -- เงินที่นับได้จริงตอนปิด
  is_active     BOOLEAN NOT NULL DEFAULT FALSE,
  auto_archived BOOLEAN NOT NULL DEFAULT FALSE,
  archived_at   TIMESTAMPTZ,
  opened_by     UUID,
  device_id     UUID,
  PRIMARY KEY (tenant_id, id)
);
-- ⭐ "1 เครื่อง มีลิ้นชักปัจจุบันได้ 1 ใบ" — ต้องผูกกับ device_id ไม่ใช่ tenant_id
-- ⚠️ ผลข้างเคียง (ADR-0004 "การผูกเครื่อง"): ย้ายเครื่องขายกลางกะ → เครื่องใหม่เปิดกะที่สองของวันเดียวกันได้
--    ขั้นตอน retire ต้องปิดกะค้างของเครื่องเดิมก่อนใน transaction เดียวกับการตั้ง devices.retired_at
CREATE UNIQUE INDEX uq_shift_active ON shifts (tenant_id, device_id) WHERE is_active;
CREATE INDEX idx_shifts_hist ON shifts (tenant_id, opened_at DESC);

> ### ⚠️ `is_active` ไม่ได้แปลว่า "กะที่ยังเปิดอยู่"
> โค้ดจริง `closeShift()` **ไม่ปลด** `isActive` — กะที่ปิดแล้วยังคง `is_active = true`
> จนกว่าจะเปิดกะใหม่แล้ว `openShift()` มา archive ให้
> ดังนั้นความหมายที่ถูกคือ **"ลิ้นชักปัจจุบันของเครื่องนี้"** ไม่ใช่ "กะที่ยังเปิด"
>
> ถ้าเผลอทำ unique index เป็น `(tenant_id) WHERE is_active` จะกลายเป็นการบังคับว่า
> **ทั้งร้านเปิดได้เคาน์เตอร์เดียวตลอดกาล** และถ้า 2 เครื่องเปิดกะตอนออฟไลน์
> ตอน sync จะชน unique → ข้อมูลลิ้นชักของเครื่องหนึ่ง**หายทั้งวัน**
>
> ถ้าอยากได้ความหมาย "เปิด/ปิด" จริง ๆ ให้เพิ่มคอลัมน์แยก:
> `status TEXT CHECK (status IN ('open','closed','archived'))` แล้วปล่อย `is_active` ทำหน้าที่เดิมไป

CREATE TABLE drawer_entries (
  tenant_id  UUID NOT NULL,
  id         UUID NOT NULL,
  shift_id   UUID NOT NULL,
  type       TEXT NOT NULL CHECK (type IN ('in','out')),
  amount     NUMERIC(12,2) NOT NULL CHECK (amount > 0),
  note       TEXT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  created_by UUID,
  PRIMARY KEY (tenant_id, id),
  FOREIGN KEY (tenant_id, shift_id) REFERENCES shifts (tenant_id, id) ON DELETE CASCADE
);
CREATE INDEX idx_drawer_shift ON drawer_entries (tenant_id, shift_id, created_at DESC);
```

### 5.7 Settings (เดิมเป็น singleton แถวเดียว → กลายเป็นแถวต่อร้าน)

```sql
CREATE TABLE settings (
  tenant_id        UUID PRIMARY KEY REFERENCES tenants(id) ON DELETE CASCADE,
  shop_name        TEXT NOT NULL,
  shop_name_en     TEXT NOT NULL,
  tax_rate         NUMERIC(5,2) NOT NULL DEFAULT 7,
  quote_valid_days INT NOT NULL DEFAULT 30,
  address          TEXT,
  phone            TEXT,
  cashier_name     TEXT,
  tax_id           TEXT,
  branch_no        TEXT,
  updated_at       TIMESTAMPTZ NOT NULL DEFAULT now()    -- ⭐ ต้องมีสำหรับ sync
);
```

### 5.8 ตารางที่เพิ่มหลัง InitialSchema

```sql
-- (#239, migration 1788652802200) งาน import snapshot แบบ background (ดู §9 ข้อ 3)
-- ⚠️ ตั้งใจไม่เปิด RLS: pos_app ไม่เคยแตะตารางนี้ — อ่าน/เขียนผ่าน ADMIN_DATA_SOURCE (platform plane) เท่านั้น
CREATE TABLE import_jobs (
  tenant_id    UUID NOT NULL,
  id           UUID NOT NULL,
  status       TEXT NOT NULL DEFAULT 'queued'
               CHECK (status IN ('queued','running','succeeded','failed')),
  payload      JSONB,                  -- snapshot ทั้งก้อน (≤10 MiB) — worker ล้างเป็น NULL เมื่องานจบ
  result       JSONB,
  error        TEXT,
  requested_by UUID,
  ip           INET,
  created_at   TIMESTAMPTZ NOT NULL DEFAULT now(),
  started_at   TIMESTAMPTZ,
  finished_at  TIMESTAMPTZ,
  PRIMARY KEY (tenant_id, id),
  FOREIGN KEY (tenant_id) REFERENCES tenants (id),
  FOREIGN KEY (requested_by) REFERENCES platform_admins (id)
);
-- import ได้ทีละงานต่อร้าน: INSERT ครั้งที่สองขณะงานแรกยัง queued/running ชน index นี้ → 409
CREATE UNIQUE INDEX uq_import_jobs_active ON import_jobs (tenant_id) WHERE status IN ('queued','running');
CREATE INDEX idx_import_jobs_tenant ON import_jobs (tenant_id, created_at DESC);

-- (08 §2 C6, migration 1788652803002) คิว "รอ owner" — รายการที่ระบบยกให้เจ้าของร้านตรวจ
CREATE TABLE owner_review_items (
  tenant_id    UUID NOT NULL REFERENCES tenants(id) ON DELETE CASCADE,
  id           UUID NOT NULL,
  kind         TEXT NOT NULL CHECK (kind IN (
                 'void_offline','credit_override','shift_uncounted','date_flag','device_force_retired',
                 'receipt_renumbered',    -- ชนิดที่ 6 + ตั้งชื่อ ck_owner_review_items_kind: migration …4400 (owner 2026-09-25)
                 'quote_conflict',        -- ชนิดที่ 7: migration …4700 (owner 2026-10-03, 08 §6.1 — บิลออฟไลน์จากใบเสนอราคาที่ชน)
                 'drawer_overdrawn_offline', -- ชนิดที่ 8: migration …4800 (owner 2026-10-03, ต่อจาก PR #580 — เงินออกจากลิ้นชักตอนออฟไลน์เกินยอดที่ควรมี)
                 'credit_not_deducted',   -- ชนิดที่ 10: migration 1788652806500 (2026-12-29 — หักจากเครดิตได้ไม่ครบ, §7.3)
                 'product_created')),     -- ชนิดที่ 9: migration 1788652805400 (2026-12-25 — สินค้าที่คนไม่ใช่เจ้าของเพิ่ม, 02 §3.2.1)
  ref_id       UUID NOT NULL,
  details      JSONB NOT NULL DEFAULT '{}',
  created_at   TIMESTAMPTZ NOT NULL DEFAULT now(),
  reviewed_at  TIMESTAMPTZ,
  reviewed_by  UUID,
  CONSTRAINT pk_owner_review_items PRIMARY KEY (tenant_id, id),
  FOREIGN KEY (tenant_id, reviewed_by) REFERENCES users (tenant_id, id) ON DELETE SET NULL (reviewed_by)  -- …4200 (เดิม …3002 ไม่มี (reviewed_by)) ดู §11
);
CREATE INDEX idx_owner_review_items_created ON owner_review_items (tenant_id, created_at DESC);
CREATE INDEX idx_owner_review_items_pending ON owner_review_items (tenant_id, created_at DESC)
  WHERE reviewed_at IS NULL;
-- …4400: หนึ่งรายการ receipt_renumbered ต่อเอกสาร — push replay ซ้ำได้ทุกรอบ (INSERT … ON CONFLICT DO NOTHING)
CREATE UNIQUE INDEX uq_owner_review_items_renumbered ON owner_review_items (tenant_id, ref_id)
  WHERE kind = 'receipt_renumbered';
-- …4700: หนึ่งรายการ quote_conflict ต่อบิล (INSERT … ON CONFLICT DO NOTHING)
CREATE UNIQUE INDEX uq_owner_review_items_quote_conflict ON owner_review_items (tenant_id, ref_id)
  WHERE kind = 'quote_conflict';
-- …4800: หนึ่งรายการ drawer_overdrawn_offline ต่อรายการเงินออก (INSERT … ON CONFLICT DO NOTHING)
CREATE UNIQUE INDEX uq_owner_review_items_drawer_overdrawn_offline ON owner_review_items (tenant_id, ref_id)
  WHERE kind = 'drawer_overdrawn_offline';
-- RLS เปิด + FORCE · policy tenant_isolation แบบมี NULLIF เหมือนตารางอื่น (…4200 แทน tenant_isolation_policy ของ …3002) ดู §11

-- (2026-10-10 บัญชีรับเงิน QR — เจ้าของร้านขอ, migration 1788652805000) บัญชีที่ลูกค้าสแกนจ่าย: PromptPay (QR ใส่ยอดเงิน) หรือรูป QR ที่อัปโหลด
CREATE TABLE payment_accounts (
  tenant_id     UUID NOT NULL REFERENCES tenants(id),
  id            UUID NOT NULL,                 -- client สร้าง (UUIDv7)
  nickname      TEXT NOT NULL,                 -- 1–40 ตัวหลัง trim (บังคับที่ service)
  bank_code     TEXT NOT NULL,                 -- SCB/KBANK/…/OTHER (บังคับที่ service — payment-accounts.rules.ts)
  kind          TEXT NOT NULL,
  promptpay_id  TEXT,                          -- ตัวเลขล้วน: เบอร์ 10 หลัก / เลขบัตร-ภาษี 13 / e-wallet 15
  image         BYTEA,                         -- ≤ 300 KB, magic bytes ตรง mime (บังคับที่ service)
  image_mime    TEXT,
  is_default    BOOLEAN NOT NULL DEFAULT false,
  sort_order    INT NOT NULL DEFAULT 0,
  created_at    TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at    TIMESTAMPTZ NOT NULL DEFAULT now(),
  deleted_at    TIMESTAMPTZ,                   -- soft delete เท่านั้น: บิลเก่ายังอ้างถึง ชื่อเล่นยังออกรายงานได้
  CONSTRAINT pk_payment_accounts PRIMARY KEY (tenant_id, id),
  CONSTRAINT ck_payment_accounts_kind CHECK (kind IN ('promptpay','image')),
  CONSTRAINT ck_payment_accounts_promptpay CHECK (kind <> 'promptpay' OR (promptpay_id IS NOT NULL AND image IS NULL)),
  CONSTRAINT ck_payment_accounts_image CHECK (kind <> 'image' OR (image IS NOT NULL AND image_mime IS NOT NULL AND promptpay_id IS NULL)),
  CONSTRAINT ck_payment_accounts_promptpay_digits CHECK (promptpay_id IS NULL OR promptpay_id ~ '^[0-9]+$'),
  CONSTRAINT ck_payment_accounts_image_mime CHECK (image_mime IS NULL OR image_mime IN ('image/png','image/jpeg'))
);
-- ค่าเริ่มต้นได้ไม่เกินหนึ่งบัญชีต่อร้าน (แถวที่ลบแล้วไม่นับ)
CREATE UNIQUE INDEX uq_payment_accounts_default ON payment_accounts (tenant_id) WHERE is_default AND deleted_at IS NULL;
CREATE INDEX idx_payment_accounts_active ON payment_accounts (tenant_id, sort_order, created_at) WHERE deleted_at IS NULL;
-- RLS เปิด + FORCE · policy tenant_isolation แบบมี NULLIF เหมือนตารางอื่น · pos_app ได้ SELECT/INSERT/UPDATE/DELETE
-- เพดาน 5 บัญชีที่ยังไม่ลบต่อร้าน: บังคับใน PaymentAccountsService ใต้ pg_advisory_xact_lock ต่อร้าน (ไม่ใช่ trigger)

-- บิลบันทึกว่ารับเงินเข้าบัญชีไหน (…5000)
ALTER TABLE sales ADD COLUMN payment_account_id UUID;
ALTER TABLE sales ADD CONSTRAINT fk_sales_payment_account
  FOREIGN KEY (tenant_id, payment_account_id) REFERENCES payment_accounts (tenant_id, id);   -- 🔴 ไม่มี ON DELETE เลย (แถวถูก soft delete เท่านั้น; SET NULL แบบไม่ระบุคอลัมน์จะ null tenant_id ด้วย — บั๊ก …3002)
ALTER TABLE sales ADD CONSTRAINT ck_sales_payment_account_qr
  CHECK (payment_account_id IS NULL OR payment_method = 'โอน/QR');
```

> **บัญชีรับเงิน QR (2026-10-10):** `POST /sales` อ่าน `payment_accounts` แบบไม่ล็อก (แถวไม่เคยถูกลบจริง) —
> FK ตอน insert บิลจับ `FOR KEY SHARE` บนแถวบัญชี หลังล็อกสินค้า/`doc_counters` ตามลำดับเดิม · ฝั่งแก้บัญชีใช้
> advisory lock ต่อร้าน + `UPDATE` ที่ไม่แตะคอลัมน์ key (`FOR NO KEY UPDATE`) จึงไม่ขวางบิล · export (`sa_payment_accounts`,
> รวมรูปและแถวที่ลบแล้ว) / import (pre-flight ตรวจกติกาเดียวกับ API, บัญชีที่ไฟล์ไม่มี → บิลได้ NULL) ·
> import (ทั้งแบบร้านว่างและ replace) ถือ `payment_accounts` แบบเดียวกับ `settings`: **แทนที่บัญชีของร้านเฉพาะเมื่อไฟล์มี `sa_payment_accounts` ที่ไม่ว่าง** —
> ไม่มี key นี้หรือเป็น `[]` = เก็บบัญชีเดิมของร้านไว้ (ไม่ลบ) และบิลในไฟล์ที่อ้างบัญชีที่ไฟล์ไม่มี → NULL ตามเดิม · การลบไม่ชน FK เพราะแบบร้านว่างยังไม่มีบิล และ replace ลบ `sales` ไปก่อนแล้ว (review 2026-10-10)

```sql
-- (2026-10-10 รูปสินค้า — เจ้าของร้านขอ, migration 1788652805100) หนึ่งรูปต่อสินค้า
ALTER TABLE products ADD COLUMN image_key TEXT;
ALTER TABLE products ADD CONSTRAINT ck_products_image_key
  CHECK (image_key IS NULL OR image_key ~ '^[0-9a-f]{32}$');
CREATE INDEX idx_products_image_key ON products (tenant_id, image_key) WHERE image_key IS NOT NULL;
```

> **รูปสินค้า (2026-10-10):** Postgres เก็บ**แค่ key** — 32 ตัวแรกของ sha256 ของไฟล์ preview — ไบต์ของรูปอยู่ใน
> volume `product-images` (`<tenantId>/<imageKey>_t.webp` ≤ 256 px, `_p.webp` ≤ 1024 px) ที่ Nginx เสิร์ฟตรงที่
> `/img/…` (`02_API_SCREENS.md §3.2`) · ตั้ง/ล้าง key = bump `updated_at` แบบเดิม จึงไปกับ keyset pull
> (`imageKey` บน wire) โดยไม่มีกติกา cursor ใหม่ — เป็นแค่อีกช่องของสินค้า ฝั่ง client จึงไม่แตะ guard สต็อกของ outbox ·
> ไฟล์ของ key เดิมถูกลบ**หลัง commit** และเฉพาะเมื่อไม่มีสินค้าใดของร้าน (รวมที่ soft delete) อ้าง key นั้น
> (`idx_products_image_key` ทำให้ตรวจเป็น index probe) · `pg_dump` **ไม่มีรูป** — `deploy/scripts/backup-db.sh` เก็บ
> volume เป็น `pos_images_<ts>.tar.gz` แยกต่างหาก · backup ของร้าน (export) เป็น `.zip` ที่มีรูป และ import
> ทั้งสองทางคำนวณ key ใหม่จากรูปที่เข้ารหัสใหม่ (`02 §3.10`) · build ออฟไลน์ (Drift) ไม่มีรูป

---

## 6. สรุป Index ทั้งหมด (ไว้ตรวจตอน review)

> ตารางนี้สรุปจาก migration จริง (2026-09-23) — DDL เต็มอยู่ใน §5 · ถ้าไม่ตรงกัน เชื่อ migration

| ตาราง | Index | ใช้ตอนไหน |
|---|---|---|
| `products` | `uq_products_partno_ci` UNIQUE `(tenant_id, lower(part_no)) WHERE deleted_at IS NULL` | ยิงบาร์โค้ด / รับของ PO — ตัวบังคับ part_no ซ้ำตัวจริง |
| `products` | `uq_products_partno` UNIQUE `(tenant_id, part_no) WHERE deleted_at IS NULL` | ของเดิม ถูกตัว `_ci` ครอบแล้ว |
| `products` | `idx_products_search` GIN **pg_trgm** (ไม่ใช่ full-text) | ช่องค้นหาหน้า Checkout & Vehicle Search — ใต้ RLS planner ยังไม่ใช้ (#16) |
| `products` | partial `WHERE stock <= min_stock AND deleted_at IS NULL` | LowStockAlert + รายงานของใกล้หมด |
| `products` | `(tenant_id, updated_at)` | keyset pull (ADR-0010) |
| `products` | `idx_products_image_key` partial `(tenant_id, image_key) WHERE image_key IS NOT NULL` | ตรวจ "ยังมีสินค้าอ้างรูปนี้ไหม" ก่อนลบไฟล์ (2026-10-10) |
| `customers` / `mechanics` | `(tenant_id, updated_at, id)` | keyset pull (ADR-0010) |
| `sales` | `(tenant_id, date DESC)` | หน้า Reports, ปิดกะ, ประวัติบิล |
| `sales` | `(tenant_id, receipt_no)` UNIQUE | หน้า Returns ค้นบิลด้วยเลขที่ |
| `sales` / `returns` / `credit_payments` | `(tenant_id, shift_id)` | รายงานปิดกะ (คิดจาก shift_id ไม่ใช่ช่วงเวลา) |
| `sale_items` | `(tenant_id, product_id)` | รายงาน "สินค้าขายดี" |
| `movements` | `(tenant_id, product_id, date DESC)` | ประวัติสต็อกรายชิ้น |
| `movements` | `uq_movements_ref` partial UNIQUE `WHERE ref_id IS NOT NULL` | กัน replay เขียน movement ซ้ำ |
| `users` | `uq_users_one_active` partial UNIQUE `(tenant_id) WHERE is_active` | owner active 1 คนต่อร้าน (08 §3) |
| `devices` | partial UNIQUE `one_pos_per_tenant`<br/>`WHERE role='pos' AND retired_at IS NULL` | บังคับ 1 เครื่องขายต่อร้าน (ADR-0004) |
| `shifts` | `uq_shift_active` partial UNIQUE `(tenant_id, device_id) WHERE is_active` | **ลิ้นชักปัจจุบัน 1 ใบต่อเครื่อง** (ไม่ใช่ "1 กะที่เปิดอยู่" — ดูกล่องใต้ §5.6) |
| `import_jobs` | `uq_import_jobs_active` partial UNIQUE `WHERE status IN ('queued','running')` | import ทีละงานต่อร้าน |
| `owner_review_items` | partial `WHERE reviewed_at IS NULL` | หน้า "รอ owner" |
| `audit_log` | `(tenant_id, created_at DESC)` | ตรวจย้อนหลัง |

> **หลักการ:** index ทุกตัว **ขึ้นต้นด้วย `tenant_id`** เพราะทุก query มี `WHERE tenant_id = ?` เสมอ

---

## 7. Business invariants ที่ backend ต้องบังคับ

> ส่วนนี้คือหัวใจ — ถ้า backend implement ไม่ตรง ร้านจะเจอ "สต็อกไม่ตรง / เงินไม่ตรง" ทันที
> ทุกข้อถอดมาจาก `pos/db.js` ซึ่งเป็น source of truth ของ behaviour

### 7.1 การขาย (`saveSale`) — transaction ที่สำคัญที่สุด

```mermaid
sequenceDiagram
    participant C as Flutter POS
    participant A as NestJS
    participant D as PostgreSQL
    C->>A: POST /v1/sales (Idempotency-Key)
    A->>D: BEGIN (TenantService.runTx ใน handler)
    A->>D: 1. claim idempotency_keys → replay ด้วย client id
    A->>D: 2. SELECT ลิ้นชักของเครื่องนี้ FOR SHARE<br/>(ไม่มี → 409 NO_OPEN_SHIFT)
    A->>D: 3. ล็อกแถวช่าง (ถ้ามี) + เช็ควงเงินเครดิต
    A->>D: 4. SELECT id,name,stock WHERE id = ANY(...)<br/>ORDER BY id FOR UPDATE
    Note over A,D: ประกอบข้อความไทย "ครบทุกบรรทัด" จากผลนี้<br/>ถ้ามีบรรทัดไหนไม่พอ → throw ทั้งบิล
    A->>D: 5. UPDATE products SET stock = stock - qty<br/>WHERE stock >= qty (assertion)
    A->>D: 6. ออกเลขใบเสร็จ (doc_counters)
    A->>D: 7. INSERT sales + sale_items (cost_at_sale)
    A->>D: 8. INSERT movements (type='sale', ref_id=sale.id)
    A->>D: 9. UPDATE customers points/total_spend<br/>+ mechanics credit_balance/สถิติ
    A->>D: COMMIT
    A-->>C: 201 + ใบเสร็จ
    A->>A: enqueue: invalidate cache, ยิง webhook, สรุปยอด
```

**ลำดับล็อก (บังคับ — ทุก write ที่แตะเงิน/สต็อกมากกว่าหนึ่งตาราง):**
`sales` → mechanic → products → `doc_counters` → customer
โดยทาง void/return ให้แทรกการอ่าน `shifts … FOR SHARE` ระหว่างล็อกบิลกับล็อกช่าง
(ตรงกับ `server/src/sales/sales.service.ts` ขั้น 1–10) — ลำดับต่างกันระหว่างสอง code path = deadlock

กติกาที่ห้ามเพี้ยน:

| กติกา | ค่า / สูตร |
|---|---|
| ตัดสต็อกแบบ **strict** | ห้าม clamp เป็น 0 — ถ้าไม่พอต้อง **throw** ทั้งบิล (ต่างจาก `adjustStock` ที่ clamp ที่ 0) |
| ข้อความ error | `สต็อกไม่พอ:\n` + ต่อบรรทัด `<name>: สต็อก <stock> แต่ต้องการ <qty>` หรือ `<name>: ไม่พบในสต็อก` — **คัดลอกตรงตัว ห้ามแปล** |
| แต้มลูกค้า | `points_granted = floor(total / 10)` |
| ปัดเงิน | ฝั่ง client: `round2(v) = round(v * 100) / 100` (แบบ JS) · ฝั่ง server คำนวณเป็น `NUMERIC`/สตางค์จำนวนเต็ม ปัดครึ่งขึ้น — ค่าที่ตกครึ่งสตางค์พอดีอาจต่างจาก Dart **โดยตั้งใจ** (ดู §7.4) |
| **ต้นทุน ณ วันที่ขาย** (ADR-0008) | `sale_items.cost_at_sale = products.cost` ที่อ่านได้ใน `SELECT … FOR UPDATE` เดียวกับที่ตัดสต็อก — ห้ามอ่านซ้ำนอก transaction และห้ามรับจาก client |
| ขายเงินเชื่อช่าง | เมื่อ `payment_method = 'เครดิตช่าง'` → `mechanics.credit_balance += total` |
| สถิติช่าง | `total_sales += total`, `total_discount`/`total_markup` จาก `mechanic_delta` — `total_credit` **ไม่เขียน** (legacy alias ของ `total_discount` จาก JS, ตัดสินใจใน #11; `POST /returns` ใช้เป็น fallback ของฐานส่วนลดเท่านั้น) |

**วิธีตัดสต็อกที่ถูกต้อง** — ต้องล็อกอ่านก่อน ไม่ใช่ `UPDATE … WHERE` เปล่า ๆ:

```sql
-- ขั้น 1: ล็อกทุกแถวที่จะแตะ "ในคราวเดียว" และเรียง id เสมอ (ORDER BY = ตัวกัน deadlock ตัวจริง)
SELECT id, name, name_th, stock
  FROM products
 WHERE tenant_id = $t AND id = ANY($ids)
 ORDER BY id
   FOR UPDATE;

-- ขั้น 2: ประกอบข้อความไทยจากผลข้างบน "ให้ครบทุกบรรทัด" แล้วค่อย throw ทีเดียว
--   • product ที่หายไปจากผล  → "<name>: ไม่พบในสต็อก"
--   • stock < qty            → "<name>: สต็อก <stock> แต่ต้องการ <qty>"

-- ขั้น 3: ตัดจริง (WHERE stock >= qty เหลือไว้เป็น assertion กันบั๊กของเราเอง)
UPDATE products SET stock = stock - $qty, updated_at = now()
 WHERE tenant_id = $t AND id = $pid AND stock >= $qty;
```

> **ทำไมต้องทำแบบนี้ ไม่ใช่ `UPDATE … WHERE` อย่างเดียว:**
> `rowcount = 0` **แยกไม่ออก**ว่า "ของไม่พอ" หรือ "ไม่มีสินค้าตัวนี้" ซึ่งเป็นคนละข้อความในของเดิม
> และ fail-fast จะได้แค่บรรทัดแรก ทั้งที่ของเดิมรวมทุกบรรทัดที่มีปัญหาแล้ว throw ทีเดียว
> (`insufficient.join('\n')`) — พนักงานจะต้องกดขายซ้ำทีละรอบเพื่อไล่ดูว่าอะไรขาดบ้าง

> **🔴 บั๊กที่มีอยู่แล้ววันนี้และควรปิดไปเลย:** โค้ดเดิม pre-check สต็อก **นอก** transaction
> แล้วค่อยเปิด transaction ตัดสต็อก — เป็น race condition จริง แค่ยังไม่เจอเพราะมีเครื่องเดียว
> การย้ายมาอยู่ใน `SELECT … FOR UPDATE` ปิดช่องนี้ไปในตัว

⚠️ **ห้ามยิง external call (พิมพ์ใบเสร็จ / LINE notify / webhook) ในระหว่าง transaction** — ให้ `enqueue` ทีหลัง

### 7.2 เลขเอกสาร (document numbers)

ปัจจุบัน client สร้างเองด้วย `docNo(prefix)` = prefix + 8 หลักท้ายของ epoch ms + 4 ตัวอักษรจาก uuid
→ **ไม่ซ้ำ แต่ไม่เรียงสวย และไม่ใช่รูปแบบที่บัญชีชอบ**

**ใครออกเลข — แก้ 2026-09-04 ตาม ADR-0007 (scrutinize รอบ 3): ขึ้นกับเฟสและบทบาทเครื่อง**

| | RC / CN (เครื่อง `pos`) | PO / QT / CP (ทุกเครื่อง) |
|---|---|---|
| เฟส 1 (ออนไลน์ล้วน) | **server ออก** จาก `doc_counters` ใต้ row lock ใน transaction เดียวกับบิล — client ไม่ส่ง `receiptNo` | **server ออก** |
| เฟส 2 (offline shell) | **เครื่อง `pos` ออกเอง ทั้งออนไลน์และออฟไลน์** (ADR-0007 addendum D4) จาก counter ใน Drift ต่อ `(device_no, doc_type, period)` server เก็บ high-water mark ด้วย `INSERT … ON CONFLICT DO UPDATE SET last_no = GREATEST(…)` + `UNIQUE` · period = นาฬิกาเครื่อง (F8/C2) · ช่วงสลับรุ่น server ยังออกให้เมื่อ body ไม่มีเลข จนปิด `DOC_NUMBER_FALLBACK` (C16) | **server ออกตลอด** (เครื่องเหล่านี้ออนไลน์เสมอ) |

เหตุผลเดิม "ถ้า server ออกเลข = ออฟไลน์ออกบิลไม่ได้" จริงเฉพาะเครื่อง `pos` ในเฟส 2 เท่านั้น
ให้เครื่องที่ออนไลน์เสมอออกเลขเองคือจ่ายค่า seed/retry โดยไม่ได้อะไร และทำให้ PO/QT ของ `backoffice`
seed ไม่ได้ (`GET /doc-counters` เป็น `pos` เท่านั้น) — รูปแบบเลขไม่เปลี่ยนระหว่างเฟส

**เคาะแล้ว (ADR-0007): เลขเรียงต่อเครื่อง รีเซ็ตรายเดือน** — ไม่ใช่ 2 ทางเลือกที่ยังตัดสินใจไม่ได้อีกต่อไป:

| แบบ | รูปแบบ | ข้อดี | ข้อเสีย |
|---|---|---|---|
| คงของเดิม (`docNo('RC')`) | `RC12345678ABCD` | ไม่ต้องแก้อะไรเลย, ใบเสร็จหน้าตาเดิม | เลขไม่เรียง, บัญชีไล่ยาก |
| **✅ เลขเรียงต่อเครื่อง — เคาะแล้ว** | `RC01-2569-08-0042` | เรียงสวย, ตรวจเลขขาดช่วงได้, ยังออฟไลน์ได้ | ใบเสร็จหน้าตาเปลี่ยน ต้องจดทะเบียนเครื่อง |

⚠️ **`device_no` ต้องซีโร่แพด 2 หลักเสมอ** (`RC01`, `RC12` — ไม่ใช่ `RC1`) เพราะ `devices.device_no`
เป็น 1..99 ถ้าไม่แพด เครื่องที่ 1 กับเครื่องที่ 12 จะพาร์สแยกกันไม่ออก (`RC1-` กับ `RC12-`
ต่างกันแค่ตัวคั่น) (ADR-0007)

⚠️ **ADR-0007 ปลดล็อกให้เริ่ม implement ได้ แต่ไม่ได้แทนการยืนยันหน้าตาใบเสร็จ** — ยังต้องให้
เจ้าของร้านเห็นตัวอย่างใบเสร็จจริงก่อนพิมพ์ใบแรก `CONTRACT.md §7` (`docNo()`) มีรูปแบบตายตัวอยู่แล้ว
ต้องอัปเดตตาม การเปลี่ยนรูปแบบยังเป็นเรื่องที่ต้องแจ้งร้านก่อน แม้ทีมเทคนิคจะเคาะรูปแบบแล้วก็ตาม

เครื่องที่ออกเลขใบเสร็จได้คือเครื่อง `role='pos'` เท่านั้น (ADR-0004) — `backoffice` ออกเลขเอกสารไม่ได้

#### 🔴 counter ในเครื่องหายได้ (Flutter Web = IndexedDB/OPFS ผู้ใช้ล้างได้)

แอปรันบน Flutter Web — Drift เก็บ counter ใน IndexedDB/OPFS ซึ่ง**ผู้ใช้หรือเบราว์เซอร์ล้างได้**
(ล้างข้อมูลเว็บไซต์, เปลี่ยนเบราว์เซอร์, โหมดส่วนตัว, ลง Windows ใหม่)

**แก้ 2026-09-23 ตาม ADR-0007 (แก้ความเข้าใจ 2026-09-04 + addendum F8):** device token อยู่ใน
IndexedDB ก้อนเดียวกับ counter — **ล้าง storage = เครื่องนั้นหายไปทั้งเครื่อง** ร้านต้อง enrol ใหม่และ
ได้ **`device_no` ใหม่เสมอ** ซึ่งชุดเลขไม่ชนกับของเก่าโดยธรรมชาติ (บิลที่หายไปคีย์ใหม่มือด้วยเลขของเครื่องใหม่
แล้วเขียนเลขใบเดิมในหมายเหตุ) ดังนั้น seed จาก server เป็น**ตาข่ายรอง** ไม่ใช่ทางหลัก

เฟส 2 ต้องมี 3 อย่างนี้ ไม่ใช่ทางเลือก (ADR-0007):

1. **seed counter จาก server ทุกครั้งที่เปิดแอป/ล็อกอิน** — `GET /doc-counters` คืน high-water
   mark ของ `(device_id, doc_type, period)` แล้วตั้ง `local = max(local, server)`
   (ครอบเคส counter เพี้ยนทั้งที่ token ยังอยู่ เช่น restore Drift จากไฟล์เก่า)
2. **เครื่องที่ไม่เคย seed เลยห้ามออกเลขออฟไลน์** (E8) — ส่วนขึ้นเดือนใหม่ตอนออฟไลน์ เริ่ม `0001` ได้เลย
   เพราะเครื่อง `pos` เป็นผู้ออก RC/CN คนเดียว
3. **ใบเสร็จที่พิมพ์ไปแล้วห้ามเปลี่ยนเลข** — "ชน UNIQUE แล้วขยับเลขแล้วลองใหม่" ใช้ได้เฉพาะ
   **ออนไลน์ก่อน server ตอบ 2xx** (`409 RECEIPT_NO_CONFLICT` → client ขยับเลขแล้วส่งซ้ำด้วย key เดิม)
   ถ้าบิลออฟไลน์ที่พิมพ์แล้วมาชนตอน `POST /sync/push` → server ตอบ `rejected` + `RECEIPT_NO_CONFLICT`
   แล้วบิลเข้าคิวให้เจ้าของร้านเคลียร์ — เลขบนกระดาษที่ลูกค้าถือไปแล้วคือเอกสารทางบัญชี
   (ตรวจชน**หลัง** replay ด้วย key และ client id — 08 B1/B2)

### 7.3 การรับคืน (`createReturn`)

* กันคืนเกิน: `qty ที่คืนได้ = qty ที่ขาย − qty ที่เคยคืนไปแล้ว` → เกินให้ throw
  `คืนเกินจำนวนที่ขาย:\n` + `<name>: คืนได้อีก <remaining> แต่ขอคืน <qty>`
* คืนส่วนลด/แต้ม/ยอดช่าง **ตามสัดส่วน** ของบรรทัดที่คืน (ไม่ใช่คืนเต็ม) · ส่วนลดคิดสะสมทุกใบลดหนี้ของบิล ทยอยคืนจนครบจึงได้เท่ายอดบิลพอดี (2026-12-26)
* `credit_balance` จะลดเฉพาะเมื่อ `refund_method = 'หักจากเครดิต'` เท่านั้น
* **ทุกยอดสะสมต้อง clamp ที่ 0 ในโค้ด** (`GREATEST(0, …)`) — `totalSpend`, `points`,
  `totalSales`, `credit_balance` ของเดิม clamp หมด นี่เป็น invariant ที่ตั้งใจ ไม่ใช่บั๊ก
  ส่วน `CHECK (… >= 0)` ใน DDL มีไว้เป็น **assertion กันบั๊กของเราเอง** เท่านั้น —
  ถ้า CHECK ยิงเมื่อไหร่ แปลว่าโค้ดเราลืม clamp ไม่ใช่ผู้ใช้ทำอะไรผิด
  ⚠️ **วันนี้มี CHECK แค่ `customers.points` กับ `mechanics.credit_balance`** — `total_spend` และ
  `total_sales` ไม่มี assertion ในฐานข้อมูล การ clamp ของสองตัวนี้พึ่งโค้ดอย่างเดียว (ดู §11)
* **ยอดที่หักจาก `credit_balance` ไม่ได้ (ช่างจ่ายไปก่อนแล้ว) ต้องไม่หายเงียบ** (2026-12-29): กฎ clamp คงเดิม แต่ใบลดหนี้/void
  ตอบ `creditNotDeducted` และลงรายการตรวจ `credit_not_deducted` ในทรานแซกชันเดียวกัน ทั้งออนไลน์และออฟไลน์
* **CHECK เงินของบิล/ใบลดหนี้** (migration 1788652806500): `ck_sales_money` (ไม่ติดลบ และ `total` = `subtotal − discount` ±0.02 โดยหยุดที่ 0),
  `ck_returns_money` (ผลต่าง ±0.02 เท่านั้น — ไฟล์เก่าอาจติดลบได้), `ck_sale_items_price`, `ck_return_items_price` ·
  บิลเครดิตที่ไม่มีช่าง: server ปฏิเสธ และ trigger `tg_sales_credit_mechanic` (migration 1788652806600) กันอีกชั้นเฉพาะ role `pos_app` ·
  ไม่ใช้ CHECK เพราะ CHECK ตรวจแถวใหม่ทุก UPDATE → บิลเก่าแบบนี้จะ void/คืนไม่ได้ และไฟล์ backup ที่มีบิลแบบนี้จะ import ไม่เข้า
  · import: pre-flight ใช้กติกาเดียวกันและบอก id · ไฟล์ที่ไม่มี subtotal/discount คำนวณจากตัวเลขที่เหลือ, `total` ไม่เดาให้
* คืนครบทั้งบิล → `sales.voided = TRUE` อัตโนมัติ
* บิลที่ `voided` แล้วห้ามคืนซ้ำ (`Bill already voided`)

### 7.4 รับของเข้า (`receivePO`) — ต้นทุนเฉลี่ยถ่วงน้ำหนัก

```
effective_new_cost = (po_item.cost > 0) ? po_item.cost : old_cost      ← ⚠️ fallback ที่ห้ามลืม
total_qty          = old_stock + new_qty
new_cost           = (total_qty > 0)
                     ? round_satang_half_up( (old_stock*old_cost + new_qty*effective_new_cost) / total_qty )
                     : effective_new_cost                              ← ⚠️ กันหารศูนย์
```

> **การปัด (แก้ 2026-09-23):** server คิดเป็นสตางค์จำนวนเต็มแล้ว**ปัดครึ่งขึ้นตามค่าจริง** ไม่ใช่ `round2`
> แบบ float ของ Dart — จึง**ต่างกันโดยตั้งใจ**ในค่าที่ตกครึ่งสตางค์พอดี เช่น 1@1.00 + 1@1.01 →
> server `1.01`, Dart `1.00` (`02_API_SCREENS.md §3.3` #26) · ลำดับล็อก: แถว PO → products เรียงตาม id

> **ทำไม fallback สองบรรทัดนี้สำคัญ:** ถ้า implement ตามสูตรกลางเปล่า ๆ ใบสั่งซื้อที่พนักงาน
> กรอกทุนเป็น 0 (เกิดบ่อยมาก — ของแถม/ของที่ยังไม่รู้ราคา) จะ **ดึงต้นทุนเฉลี่ยของสินค้านั้นลงเข้าใกล้ 0 อย่างถาวร**
> แล้วรายงานกำไรจะบวมผิดไปตลอด โค้ดเดิมกันไว้แล้ว (`purchase_orders_repository.dart:121-125`) — ต้องพกมาด้วย
> เสริมเกราะอีกชั้นด้วย `CHECK (cost >= 0)` ที่ `po_items` (มีแล้วใน migration)

* จับคู่ด้วย `part_no` — บรรทัดที่ไม่เจอสินค้า **ไม่ error** แต่คืนกลับมาเป็น list `unmatched`
* รับของแล้ว `status = 'received'` — **รับซ้ำไม่ได้** (endpoint ต้อง idempotent, เช็ค status ใน transaction)
  ⚠️ ข้อนี้เป็น **ของใหม่** — โค้ดเดิมไม่มี status guard เลย รับซ้ำได้และสต็อกจะบวกซ้ำ

### 7.5 กะ / ลิ้นชัก (`openShift` / `closeShift`)

* ~~เปิดกะวันเดียวกันซ้ำ → คืนกะเดิม ไม่สร้างใหม่~~ — ยกเลิกโดย `08 §11` (หลายกะต่อวัน): server ตั้งแต่ slice 7 (#282, PR #311) · Drift ตั้งแต่ PR #456 (#453, 2026-09-27) · ตอนนี้ `id` ที่มีอยู่แล้ว → คืนกะนั้น ไม่ archive · อย่างอื่นเปิดกะใหม่เสมอ
* เปิดกะใหม่ → **archive กะเก่าก่อนเสมอ** (ถ้ากะเก่าไม่เคยปิด ให้ตั้ง `auto_archived = TRUE`) — *ห้ามทำข้อมูลวันเก่าหาย*
* ปิดกะแล้วยังเพิ่มเงินเข้า-ออกไม่ได้ → throw `ลิ้นชักปิดแล้ว ไม่สามารถบันทึกรายการเงินเพิ่มได้`
* **⭐ ปรับปรุงที่แนะนำ:** ผูก `sales.shift_id` / `returns.shift_id` ตอนบันทึก
  ปัจจุบันรายงานปิดกะคำนวณจาก "บิลที่เวลาอยู่ระหว่าง openedAt–now" ซึ่งพังทันทีถ้ามี 2 เครื่องหรือข้ามเที่ยงคืน

### 7.6 อื่น ๆ

* `quotes` / `parked_sales` **ไม่แตะสต็อกเด็ดขาด**
* `adjustStock` (ปรับสต็อกมือ) **clamp ที่ 0** — ต่างจากการขาย
* CSV export ทุกช่องต้องผ่าน `csvSafe()` (กัน formula injection: ค่าที่ขึ้นต้นด้วย `= + - @`)

---

## 8. Row-Level Security (RLS)

```sql
ALTER TABLE products ENABLE ROW LEVEL SECURITY;
ALTER TABLE products FORCE ROW LEVEL SECURITY;   -- ให้มีผลกับเจ้าของตารางด้วย

-- ⚠️ ต้องใส่ `, true` (missing_ok) — ไม่งั้นถ้าลืม set จะได้ error 22P02 = HTTP 500
--    แบบนี้จะ fail-closed คือได้ 0 แถว ซึ่งปลอดภัยกว่าและ debug ง่ายกว่า
CREATE POLICY tenant_isolation ON products
  USING      (tenant_id = NULLIF(current_setting('app.tenant_id', true), '')::uuid)
  WITH CHECK (tenant_id = NULLIF(current_setting('app.tenant_id', true), '')::uuid);
-- ทำซ้ำกับทุกตารางธุรกิจ — migration 1788652800001 วน TENANT_SCOPED_TABLES (25 ตาราง)
-- ตารางที่เพิ่มทีหลังต้องต่อท้าย list นั้น (schema test ตรวจว่าทุกตารางมี RLS + grant)
```

**ตารางที่อยู่นอก policy ข้างบน (ตรวจกับ migration 2026-09-23):**
- `tenants`, `platform_admins` — ตาราง global ไม่มี `tenant_id`
- `import_jobs` — ตั้งใจไม่เปิด RLS เพราะ `pos_app` ไม่เคยแตะ (platform plane เท่านั้น)
- `owner_review_items` — policy เขียนแยกใน …3002 (ไม่มี `NULLIF`) → แก้แล้วใน …4200 เป็น `tenant_isolation` แบบเดียวกับตารางอื่น ดู §11

**สิ่งที่ตั้งไว้ที่ role `pos_app` (migration 1788652800001 / 1788652802131 / 1788652804100):**
- `GRANT SELECT, INSERT, UPDATE, DELETE` ทุกตาราง **ยกเว้น `movements` และ `audit_log` = `SELECT, INSERT` เท่านั้น** (`audit_log` ถูก REVOKE UPDATE/DELETE ใน …4100, #399) · `tenants` = `SELECT` อย่างเดียว · `platform_admins` = ไม่มีสิทธิ์เลย (เก็บ password hash, เขียน/อ่านผ่าน admin เท่านั้น) (…5500, 2026-12-29)
- `statement_timeout = 25s`, `idle_in_transaction_session_timeout = 5s`
  (ห้ามตั้ง `statement_timeout` ≤ `CLAIM_LOCK_TIMEOUT` — ทำให้ `503 IDEMPOTENCY_KEY_IN_FLIGHT` ไม่มีทางเกิด)
- ฟังก์ชัน `SECURITY DEFINER` สำหรับงานที่ต้องหาข้ามร้านก่อนรู้ tenant (migration …002 / …3003):
  `auth_lookup_device_by_token`, `auth_lookup_user_for_login`, `auth_enrol_device`,
  `auth_lookup_device_and_active_user` — ทุกตัว `SET search_path = public` และ `GRANT EXECUTE` ให้ `pos_app`

* app เชื่อมด้วย role ที่ **ไม่ใช่** superuser และ **ไม่ใช่** table owner (ไม่งั้น RLS ถูกข้าม)
* งาน background (BullMQ worker) ก็ต้อง `SET LOCAL app.tenant_id` เหมือนกัน — เอา `tenantId` ใส่ใน job payload
  🔴 **กับดัก:** ถ้า job throw นอก transaction ค่า `app.tenant_id` จะ**ค้างอยู่บน connection ใน pool**
  แล้ว job ของร้านถัดไปจะสืบทอด tenant ผิด → **บังคับให้ทุก job body ห่อ transaction เสมอ**
  หรือใช้ `set_config(…, true)` + `RESET` ใน `finally`
* role ที่ `BYPASSRLS` ใช้เฉพาะ **admin/platform plane** (`/platform/*`, ADR-0002) ไม่ใช่งานทั่วไป —
  และต้องเป็น **DataSource คนละตัว** จาก traffic ปกติของ `/api/*` ถ้าใช้ pool เดียวกัน โค้ดของร้าน
  มีสิทธิ์หลุดไปวิ่งบน connection ที่ไม่มี RLS (ADR-0002)

> ### สถานะร้าน (`tenants.status`) บังคับที่ `TenantGuard` ไม่ใช่ใน RLS predicate (ADR-0003)
> `TenantGuard` อ่าน `tid` จาก JWT แล้วเช็ค `tenants.status` **ก่อน** ทุกครั้ง — ถ้าไม่ `active`
> ให้ปฏิเสธคำขอและ **ไม่** เรียก `setRequestTenant()` → `TenantService.runTx` ไม่มีค่าให้
> `set_config('app.tenant_id', …)` เอาไปใช้ (ADR-0003 amendment) → policy ด้านบนคืน 0 แถวเอง
> โดยอัตโนมัติอยู่แล้ว (จาก `NULLIF(..., '')`) — ได้ defence-in-depth ฟรี โดยไม่ต้องแตะ policy สักตัว
>
> **ห้ามใส่ `status` ลงใน policy** (เช่น `AND EXISTS (SELECT 1 FROM tenants WHERE id = tenant_id
> AND status = 'active')`) เพราะจะกลายเป็น subquery ที่วิ่ง**ต่อแถว ทุกตาราง ทุก query** —
> จ่ายค่า performance ตลอดชีพระบบ เพื่อกันเคสที่เกิดปีละครั้ง เช็คที่ guard = ครั้งเดียวต่อ request
> และให้ผลเหมือนกันเป๊ะ (ADR-0003)

> ### 🔴 ราคาที่ต้องจ่ายของ RLS ที่เอกสารเวอร์ชันแรกไม่ได้บอก
> **1. รายงานข้ามร้านต้องใช้ `BYPASSRLS`** — ตารางเปรียบเทียบใน `03` บอกว่า T1 ทำรายงานรวมทุกร้าน
> ได้ด้วย query เดียว ซึ่งจริง **แต่ทำผ่าน role ปกติไม่ได้เลย** ต้องมี role ที่ข้าม RLS
> ซึ่งกลายเป็น**ช่องรั่วที่ใหญ่ที่สุดในระบบ** → ต้องเป็น endpoint แยก + audit ทุกครั้งที่เรียก
>
> **2. บังคับทุก request อยู่ใน transaction = ใช้ read replica ไม่ได้**
> TypeORM transaction วิ่งเข้า master เสมอ ดังนั้นถ้าห่อ `GET` ทุกตัวด้วย `BEGIN/COMMIT`
> เพื่อให้ `SET LOCAL` ปลอดภัย **replica ในไดอะแกรมจะไม่ได้รับ traffic เลย**
> → ต้องเลือก: ยอมสละ replica ในเฟส 1 (แนะนำ — ร้านเดียวยังไม่ต้องใช้)
> หรือใช้ `set_config(…, false)` + reset ที่ชั้น pool ซึ่งเสี่ยงกว่ามาก

---

## 9. แผนย้ายข้อมูลจากของเดิม (data migration)

> ⚠️ **2026-10-05 (#616):** id ทุกตัวเป็น UUID แล้ว — tenant import **ปฏิเสธ** snapshot จากแอปเดิม
> (id แบบ `c1`, `sh_{dateStr}_{n}` ฯลฯ) และนำเข้าได้เฉพาะ snapshot จาก `/backup/export` ของ server นี้เอง
> ([ADR-0010 addendum 2026-10-05](adr/0010-client-write-through-cache.md)) · เนื้อหาด้านล่างเก็บไว้เป็นประวัติ

แอปมี `SnapshotRepository.exportSnapshot()` อยู่แล้ว → ได้ JSON รูปแบบ `sa_*` + `__meta`
ใช้อันนี้เป็นทางเข้าได้เลย ไม่ต้องเขียน exporter ใหม่

```mermaid
flowchart LR
  A["POS เครื่องร้าน<br/>Drift/SQLite"] -->|"exportSnapshot() → .json"| B["ไฟล์ backup"]
  B -->|"POST /platform/tenants/{id}/import (ADR-0005)"| C["NestJS import job<br/>(BullMQ, ทีละ tenant)"]
  C --> D[("PostgreSQL")]
  D -->|"GET /v1/sync/bootstrap"| E["POS เครื่องใหม่"]
```

ขั้นตอน:
1. สร้าง `tenants` + `users` + `devices` ให้ร้านผ่าน `POST /platform/tenants` (ADR-0001) — ไม่ insert มือ
2. **Pre-flight scan ก่อนแตะ DB** (สแกน JSON อย่างเดียว ยังไม่ insert, รันแบบ synchronous ในคำขอ
   `POST .../import` เอง — ไฟล์เสียได้ 400/409 ทันที) — ถ้าเจอต้องหยุดและตัดสินใจก่อน **(ครบทุกข้อแล้ว,
   #239, `server/src/platform/snapshot-preflight.ts` + `snapshot-tombstones.ts`):**
   - สินค้าที่ `stock < 0` → `CHECK (stock >= 0)` จะ rollback ทั้งร้านเพราะสินค้าตัวเดียว
   - `category` ที่สินค้าอ้างถึงแต่ไม่มีในรายการหมวด
   - `createdAt`/`updatedAt`/`deletedAt` และวันที่อื่นทุกจุดที่ `parseDate()` อ่าน (ไม่ใช่แค่
     `createdAt`) ที่ parse ไม่ได้ — เดิม parse ไม่ได้แล้วเงียบ ๆ กลายเป็นเวลา import ปัจจุบัน
   - เลขเอกสารซ้ำ (`receipt_no` / `po_no` / `quote_no` / `cn_no`, และ `receipt_no` ของ
     credit payment — คนละตารางกับ `sales.receipt_no`)
   - ค่าที่เดิม clamp เงียบ ๆ (validate ก่อน แล้วค่อย clamp — บทเรียนจาก #22): `credit_balance`
     ติดลบ, `points`/`minStock` ติดลบ, และ `qty` ของบรรทัดขาย/คืน/PO/ใบเสนอราคาที่เป็น 0, ติดลบ,
     ไม่ใช่จำนวนเต็ม หรือหายไปเฉย ๆ — ทุกจุดปฏิเสธเป็น 400 พร้อม id แทนการ clamp
   - `deletedAt` บนลูกค้า/ช่าง (Drift schema v2) และสินค้า (ไฟล์จาก server ตั้งแต่ 2026-12-29) — import เป็นแถว soft-deleted ตามไฟล์ ไม่ใช่แถว live
3. **นำเข้าเป็น background job** (BullMQ, ตัดสินโดยเจ้าของโปรเจกต์ 2026-09-15, #239): `POST
   .../import` ตอบ `202 Accepted` พร้อม `jobId` ทันทีหลัง pre-flight ผ่าน, worker แยก
   (`TenantImportProcessor`) เป็นคนเขียนจริงตามลำดับ dependency ด้านล่าง — `GET
   .../import/:jobId` เช็คสถานะ (`queued|running|succeeded|failed`) ได้ เหตุผล: import
   synchronous ใช้เวลาประมาณ 6.4 วินาทีต่อ 2 MiB (วัดจริง) ขณะที่ nginx จำกัด
   `proxy_read_timeout 30s` — ไฟล์ร้านที่ใหญ่ขึ้นจะโดน 504 ทั้งที่ transaction ไปสำเร็จจริง แล้ว
   retry จะเจอ 409 ที่งงว่าเกิดอะไรขึ้น:
   `categories → products → suppliers → customers → mechanics → sales/sale_items →
   returns/return_items → credit_payments → purchase_orders/po_items → quotes/quote_items →
   movements → shifts → drawer_entries → parked_sales → settings → tenant_meta`
4. รันทั้งหมดใน transaction เดียวต่อ tenant (ภายใน worker) — ล้มก็ rollback ทั้งร้าน
5. **ตรวจ 6 ค่าหลังย้าย** (ไม่ตรง = หยุด แล้วหาเหตุ):
   - `SUM(sales.total)` เท่ากับของเดิม
   - `SUM(products.stock)` เท่ากับของเดิม
   - `COUNT(*)` ทุกตารางเท่ากัน
   - แต้มลูกค้า/ยอดซื้อสะสมทุกคนเท่ากัน
   - `credit_balance` ของช่างทุกคนเท่ากัน **และ** `SUM(credit_payments.amount)` เท่ากัน
   - ยอดลิ้นชักของกะล่าสุด (`starting_cash` + entries) เท่ากัน
6. เก็บ snapshot เดิมไว้ **อย่างน้อย 90 วัน** ก่อนลบ

> ### 🔴 3 ตารางที่คนมักลืม import
> `credit_payments` (ประวัติช่างมาจ่ายหนี้), `drawer_entries` (เงินเข้า-ออกลิ้นชัก), `parked_sales`
> — ตกอันแรกอันเดียว ยอด `credit_balance` ของช่างจะไม่มีที่มา และงบช่างย้อนหลังผิดทั้งหมด

**กับดักที่เจอแน่ ๆ:**
* **`shifts` ใน snapshot ไม่มีฟิลด์ `id` เลย** และ drawer entries ฝังอยู่ในตัว shift
  (ของเดิม `shifts.id` เป็น auto-increment ที่ไม่เคย export) → ตอน import ต้อง **สร้าง id ขึ้นมาเอง**
  ตามกติกาที่กำหนดไว้ เช่น `sh_{dateStr}_{ลำดับ}` แล้ว map `drawer_entries.shift_id` ตามนั้น
* `zone` (คอลัมน์เก่า) ต้อง migrate เป็น `category` — ของเดิมทำตอน "อ่าน" ไม่ใช่ตอนเก็บ ต้องทำให้จบตอน import
* `customers.created_at` เป็น TEXT — parse ให้ถูก timezone
* float → NUMERIC: ค่าอย่าง `123.45000000000002` ต้อง `round2` ก่อนใส่
* `categories` ที่มีสินค้าอ้างถึงแต่ไม่มีในตาราง (ข้อมูลเก่าไม่ clean) → สร้าง category ให้อัตโนมัติ
  **แต่ห้ามใส่ FK `products.category → categories`** — ดู §10 (ของเดิมตั้งใจให้เป็น orphan ได้)
* **ประวัติอ้างถึงแถวที่ร้านลบทิ้งไปแล้ว (#238 — เจ้าของโปรเจกต์เคาะ 2026-09-15: ตัวเลือก (a) tombstone)**
  Drift ไม่มี FK และลบแบบ hard delete ทุกที่ ไฟล์จริงจึงมี `movements` ที่อ้างสินค้าที่หายไปแล้ว
  มี `sales` ที่อ้างลูกค้า/ช่างที่หายไป และมี `credit_payments` ที่อ้างช่างที่หายไป ถ้าไม่จัดการ Postgres จะชน FK → 500 ทั้งร้าน
  → import สร้าง **แถว soft-deleted หนึ่งแถวต่อ id ที่หายไป** ดังนี้
  - `deleted_at` = เวลา import
  - ชื่อเอามาจากชื่อที่ประวัติคัดลอกเก็บไว้ (`movements.name/part_no`, `sale_items.name/part_no`, `sales.customer_name`,
    `sales.mechanic_name`, `returns.mechanic_name`)
  - ยอดสะสมเป็นศูนย์
  - ติดป้าย `import-tombstone` (`products.brand`, และ `customers.code`/`mechanics.code` = `import-tombstone:<id>`)
  - นับจำนวนต่อตารางลง `audit_log.after` ใน transaction เดียวกับ import

  tombstone ไม่ชน `uq_products_partno(_ci)` เพราะทั้งสอง index เป็น partial `WHERE deleted_at IS NULL`
  และไม่คืนชีพเป็นแถว live
  **อ้างถึงแต่ไม่มีชื่อให้เก็บเลย** → pre-flight ตอบ 400 พร้อมรายการ id (ห้ามสร้างบิลปลอม เพราะเท่ากับสร้างเงิน —
  เหตุผลนี้ของผู้ทำ ไม่ใช่สิ่งที่เจ้าของโปรเจกต์เคาะไว้ตรง ๆ ใน #238 แต่เป็นข้อสรุปที่จำเป็นเพื่อให้ "ใบลดหนี้ที่บิลต้นทางหายไป"
  ก็ต้องตอบ 400 ด้วยเหตุผลเดียวกัน) — `server/src/platform/snapshot-tombstones.ts`

* **`suppliers.product_id` เป็น FK เหมือนกัน แต่ราคาซัพพลายเออร์ไม่ใช่ "ประวัติ" (#252 — เจ้าของโปรเจกต์เคาะ 2026-09-15)**
  รอบตรวจ PR #252 พบว่าสินค้าที่ถูกเพิ่มพร้อมราคาซัพพลายเออร์ (`SuppliersRepository`) แล้วลบทิ้งทันที
  **ก่อนเคยลงสต็อกหรือขาย** จะไม่มี `movements`/`sale_items` อ้างถึงเลย — ไม่มีชื่อให้ตั้ง tombstone จากที่ไหนเลย
  เดิมโค้ดจะปฏิเสธไฟล์ทั้งไฟล์ด้วย 400 `unnamed` แม้ราคาซัพพลายเออร์ไม่ใช่สิ่งที่ต้องกู้คืน
  → ตัดสินใจใหม่: แถว `sa_suppliers` ที่อ้าง `product_id` ที่ไม่อยู่ในไฟล์ **และ**ไม่ถูก tombstone ด้วยเหตุอื่น
  (เช่นมี `movements` อ้างสินค้าเดียวกันอยู่) → **ทิ้งแถวนั้น** ไม่ import ไม่ปฏิเสธทั้งไฟล์
  นับจำนวนลง `droppedSuppliers` ทั้งใน `audit_log.after`, response ของ import และรายงาน pre-flight
  ถ้าสินค้าตัวนั้นถูก tombstone อยู่แล้ว (มีประวัติอื่นอ้างถึงจริง) แถวซัพพลายเออร์จะถูกเก็บไว้ตามเดิม

---

## 10. นโยบายการลบ (ต้องประกาศให้ชัด ไม่งั้นปุ่มลบที่ใช้อยู่ทุกวันจะพัง)

ของเดิมลบแบบ **hard delete ทั้งหมด** เพราะ localStorage ไม่มี FK เลยไม่เคยเจ็บ
พอมี composite FK จริง `DELETE /customers/:id` จะกลายเป็น 500 ทันทีที่ลูกค้าคนนั้นมีบิล

| ตาราง | นโยบาย | เหตุผล |
|---|---|---|
| `products` | **soft delete** (`deleted_at`) | มี `sale_items` / `movements` อ้างถึง + ต้องส่ง tombstone ตอน sync |
| `customers` | **soft delete** | `sales.customer_id` อ้างถึง — บิลเก่ายังโชว์ชื่อได้จาก `sales.customer_name` ที่ denormalize ไว้ |
| `mechanics` | **soft delete** | เหมือนกัน + ยอดเครดิตค้างต้องตามได้ |
| `categories` | **hard delete ได้** | ของเดิมลบแค่แถวในตาราง **ไม่แตะ `products.category`** — เป็น orphan by design และ `catColor()` มี hash fallback → **ห้ามใส่ FK `products → categories`** |
| `suppliers`, `parked_sales`, `quotes` | hard delete | ไม่มีใครอ้างถึง |
| `sales`, `returns`, `movements`, `credit_payments`, `shifts` | **ห้ามลบเลย** | เป็น ledger การเงิน — ยกเลิกด้วย `voided` / `cancelled` เท่านั้น · ⚠️ บังคับที่ฐานข้อมูลได้แค่ `movements` (GRANT แค่ SELECT/INSERT) — อีก 4 ตาราง `pos_app` ยังมีสิทธิ์ DELETE จึงพึ่งโค้ดอย่างเดียว (ดู §11) |

**ผลต่อ API:** `DELETE` ที่เป็น soft delete ต้องคืน `200` เสมอเหมือนเดิม client ไม่ต้องรู้ว่าเปลี่ยนวิธี
และ `GET` ทุกตัวต้องกรอง `WHERE deleted_at IS NULL` (ยกเว้น endpoint sync ที่ต้องเห็น tombstone)

> **ทำไมตารางข้างบนต้องแม่นเป๊ะ (ADR-0005):** ระบบ**ไม่มี point-in-time restore รายร้าน** —
> เลือกรับปาก export (`POST /backup/export`) แต่ไม่รับปาก restore เพราะ restore รายร้านบน
> shared-schema ต้องมี nightly per-tenant dump แยกทุกร้าน + สคริปต์ลบ-แล้ว-โหลดกลับที่เรียงตาม FK
> ให้ถูกทุกตาราง ทำครึ่ง ๆ กลาง ๆ แย่กว่าไม่ทำ (restore พลาด = ข้อมูลร้านอื่นเสียหายด้วย)
> **soft delete จึงเป็นกลไกเดียวที่กู้ "ลบผิด" ได้** — ต้องตรวจให้แน่ใจว่าทุกตารางที่ผู้ใช้กดลบได้
> เอง (ผ่านหน้าจอ ไม่ใช่แค่ระบบภายใน) เป็น soft delete จริงตามตารางนี้ ไม่ใช่หลุด hard delete ไป

---

## 11. สิ่งที่ DB ยัง "ไม่มี" และควรคุยกัน

| ประเด็น | ทำไมสำคัญ |
|---|---|
| **ยังไม่มีตารางภาษี/ใบกำกับภาษีเต็มรูป** | ร้านออกใบกำกับอย่างย่อ ถ้าลูกค้าขอเต็มรูป ต้องมี `tax_invoices` แยก (ยกมาจาก scope เดิมที่ยังไม่ทำ) |
| ~~`sales` ไม่เก็บ `cost` ตอนขาย~~ **เคาะแล้ว (ADR-0008)** | เพิ่ม `sale_items.cost_at_sale` ใน DDL §5.4 + กฎใน §7.1 แล้ว (2026-09-04) — ฝั่ง Drift ทำเสร็จก่อนหน้า (schema v2) |
| **ไม่มี soft delete ครบทุกตาราง** | ตอน sync การลบต้องส่งเป็น tombstone ไม่งั้นเครื่องอื่นจะ resurrect ข้อมูลที่ลบไปแล้ว |
| ~~หลายร้าน = หลาย timezone?~~ **เคาะแล้ว (ADR-0003)** | เพิ่ม `tenants.timezone TEXT DEFAULT 'Asia/Bangkok'` แล้ว (§5.1) เพราะ `shifts.date_str` และรายงานรายวันทุกใบขึ้นกับค่านี้ |
| ~~`customers` / `mechanics` / `settings` ยังไม่มี `updated_at`~~ **ปิดแล้ว** | ทั้งสามตารางมี `updated_at` ใน Postgres แล้ว และ `customers`/`mechanics` มี keyset index `(tenant_id, updated_at, id)` (migration …4000) |
| ~~บั๊ก: policy RLS ของ `owner_review_items` ไม่มี `NULLIF`~~ **แก้แล้ว (migration …4200)** (เดิม …3002 บรรทัด 55–56) | …4200 สร้าง policy ใหม่ชื่อ `tenant_isolation` แบบมี `NULLIF` เหมือนตารางอื่น (เทสต์: `schema.e2e-spec.ts`) · เดิม: request ที่ไม่มี `app.tenant_id` จะได้ `''::uuid` → error 22P02 = HTTP 500 แทนที่จะได้ 0 แถว (ผิดกติกา §8) และชื่อ policy เป็น `tenant_isolation_policy` ไม่ใช่ `tenant_isolation` — **แก้ด้วย migration ใหม่ ห้ามแก้ไฟล์เดิม** |
| ~~บั๊ก: FK `(tenant_id, reviewed_by) … ON DELETE SET NULL`~~ ของ `owner_review_items` **แก้แล้ว (migration …4200)** (เดิม …3002 บรรทัด 34) | …4200 เปลี่ยนเป็น `ON DELETE SET NULL (reviewed_by)` (เทสต์: `schema.e2e-spec.ts`) · เดิม: ตั้งทั้งสองคอลัมน์เป็น NULL แต่ `tenant_id` เป็น NOT NULL → ลบ user ที่เคยรีวิวรายการแล้ว error · แก้เป็น `ON DELETE SET NULL (reviewed_by)` (Postgres 15+) |
| **"ห้ามลบ" ledger ยังพึ่งโค้ดอย่างเดียว** | `pos_app` มี DELETE บน `sales`/`returns`/`credit_payments`/`shifts` — ถ้าอยากให้ DB บังคับ ต้อง REVOKE (ตรวจก่อนว่า import/rollback ไม่ได้ใช้ DELETE ผ่าน role นี้) |
| **ยอดสะสมที่ไม่มี CHECK** | `customers.total_spend`, `mechanics.total_sales` ไม่มี `CHECK (>= 0)` เป็น assertion แบบ `points`/`credit_balance` (§7.3) |
| **`InitialSchema` ถูกแก้หลังรันไปแล้ว** (commit `225ecf7`: role CHECK, ลบ `pin_hash`) | DB ใหม่กับ DB ที่ migrate มาได้ schema เดียวกันแต่คนละทาง (`…3001` ใช้ `IF EXISTS` จึงไม่พัง) — กติกาต่อไป: migration ที่รันแล้วห้ามแก้ ให้เพิ่มไฟล์ใหม่ |
| ~~**`sales.sync_status`**~~ | ~~ถ้าจะทำโหมดออฟไลน์ ต้องมี `('local'\|'confirmed'\|'rejected')`~~ + คิวให้เจ้าของร้านเคลียร์บิลที่ server ปฏิเสธหลังพิมพ์ใบเสร็จไปแล้ว — ซ่อนไว้ใน log ไม่ได้ · **2026-09-15: ไม่ทำคอลัมน์ — สถานะอยู่ใน outbox ของเครื่อง, คิวคือหน้า "รอ owner" (08 §7, §14)** |

---

**ถัดไป:** [`02_API_SCREENS.md`](02_API_SCREENS.md) — แต่ละหน้าจอยิง API อะไรบ้าง
