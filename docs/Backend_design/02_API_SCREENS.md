# 02 — หน้าจอ → API (Screen-to-Endpoint Map)

> **สำหรับทีม backend:** แอปมี **11 หน้าจอ** เอกสารนี้บอกว่าแต่ละหน้าจอ "ยิงอะไร ตอนไหน"
> ข้อมูลนี้ไม่ได้เดา — อ่านจากโค้ดจริงว่าหน้าจอเรียก repository method ไหนบ้าง
> แล้วแปลง repository method → REST endpoint
>
> **สำหรับทีม Flutter:** ตารางเดียวกันนี้บอกว่า repository ตัวไหนต้องเปลี่ยนไปเรียก HTTP
>
> งงกับ key? อ่าน [`00_BASICS.md#keys`](00_BASICS.md#keys) หรือฉบับย่อ [`01_DATABASE.md#keys`](01_DATABASE.md#keys) —
> `(tenant_id, id)` คือ **composite primary key** อันเดียว ไม่ใช่ PK สองอัน
>
> **อย่าสับสน:** `Idempotency-Key` (HTTP header กันยิงซ้ำ) ในเอกสารนี้ ≠ database key ข้างต้น — คนละเรื่องกัน

---

## 1. กติกากลางของ API

### 1.1 รูปแบบ

| หัวข้อ | ข้อกำหนด |
|---|---|
| Base path | `/api/v1` (ล็อกเวอร์ชันไว้ตั้งแต่วันแรก) · *(2026-09-23 ตรวจกับโค้ด: admin plane ก็อยู่ใต้ prefix นี้ด้วยเป็น `/api/v1/platform/*` — ดู §4.1 · ส่วน `GET /health/live`, `/health/ready`, `/metrics` **อยู่นอก prefix** ที่ root — `app.setup.ts:120-126`)* |
| Auth | `Authorization: Bearer <JWT>` ทุก endpoint ยกเว้น `/auth/*` และ `/health/*` · *(2026-09-23: ยกเว้น `/metrics` ด้วย (Nginx ตอบ 404 จากข้างนอก) · `GET /auth/me` ต้องมี JWT · `POST /sync/push` ใช้ `X-Device-Token` แทน JWT และ `POST /sync/discards` รับได้ทั้งสองแบบ — `sync.controller.ts:56,77`)* |
| Tenant | **อ่านจาก JWT claim `tid` เท่านั้น** — ห้ามรับ `tenantId` จาก body/query เด็ดขาด (ไม่งั้นปลอมข้ามร้านได้) |
| Device | JWT พก `did` (device id) + `drole` (`pos` / `backoffice`) เพิ่มจาก `tid` — guard ตรวจ `drole` **ต่อ endpoint** ตามคอลัมน์ "Device role" ใน §4 (ADR-0004) · **ที่มา:** `POST /auth/token` รับ `deviceToken` (ได้จาก `POST /auth/device` ด้วย enrolment code ที่ owner ออกผ่าน `POST /devices`) แล้ว server resolve เป็น `did`/`drole` เอง **ห้ามรับ `deviceId` จาก body** ไม่มี token = ไม่มี `drole` = เรียกได้เฉพาะแถว "ทั้งคู่" ในฐานะ `backoffice` (ADR-0004 "การผูกเครื่อง") · *(2026-09-23: ยกเว้น route ที่ต้องมี `did` ตาม F6 และ route ที่ออกเลขเอกสารในชุดของเครื่อง — ไม่มี `did` = `403 DEVICE_ROLE_FORBIDDEN` ดูคอลัมน์ Auth ใน §4.2)* · 🔴 **role ของคนมีค่าเดียว `owner`** (2026-09-15 E1, ADR-0004/0009 addendum รอบ 2) — ไม่มี guard ตรวจ role คน เหลือแค่ "ล็อกอินแล้ว" + device role |
| อายุ token (ADR-0009) | **access 15 นาที** · **refresh หมดอายุ 04:00 ตาม `tenants.timezone`** (ไม่ใช่ 24 ชม.นับจากล็อกอิน; refresh ที่ออกหลัง 03:00 หมดอายุ 04:00 ของวันถัดไป) · `/auth/refresh` ต้องเช็ค `users.is_active` + `tenants.status` + `devices.retired_at` ของ `did` ทุกครั้ง *(+ `users.password_changed_at`: `iat` ก่อนหน้านั้น = 401 — ADR-0009 addendum 2026-09-26, #443 PR3)* · ~~**ไม่มี** refresh rotation~~ *(2026-10-22, ADR-0009 addendum ร่าง รอ owner: refresh token ใช้ได้ครั้งเดียว — ใบที่เพิ่งถูกแทนตอบได้ (ด้วยใบปัจจุบัน) ครั้งเดียว ภายใน 24 ชม. และก่อนใบปัจจุบันถูกส่งมา นอกนั้น = ใช้ซ้ำ → 401 + ปิดทั้งสาย, เก็บใน `refresh_families` ไม่ใช่ Redis)* และ **ไม่มี** denylist ใน Redis |
| Token audience | guard ของ `/api/*` **ปฏิเสธ token ที่ `aud != "tenant"`** และ guard ของ `/platform/*` **ปฏิเสธ `aud != "platform"`** — token ข้ามฝั่งกันไม่ได้แม้แต่กรณีเดียว **ไม่มี role ของร้านไหนเรียก `/platform/*` ได้ แม้แต่ `owner`** (ADR-0002) |
| ลายเซ็น / ที่เก็บ token (ADR-0009 addendum 2026-09-09) | **RS256** + header `kid` · verifier รับเฉพาะ `RS256` (ห้าม HS256 / `none`) · private key มีเฉพาะ process ที่มี `/auth/*` · claim บังคับ `iss`, `aud`, `sub`, `iat`, `exp`, `jti`, **`typ`** (`access`/`refresh` — `/api/*` รับเฉพาะ `access`, `/auth/refresh` รับเฉพาะ `refresh`) · *(#443 PR3: + `pwchange` — รับเฉพาะ `POST /auth/change-password`)* · skew 30 วินาที · web: **access ใน memory, refresh ใน IndexedDB** ห้าม localStorage · token ทาง header เท่านั้น ห้าม query string · `pino` redact `authorization` + body ของ `/auth/*` · **ทุก endpoint ใน `/auth/*` เขียน `audit_log`** |
| Content | `application/json; charset=utf-8` |
| Pagination | `?page=1&limit=50` (default 50, max 200) |
| เวลา | ISO-8601 UTC ทุกที่ (`2026-08-25T03:12:00Z`) |
| id | id ของ entity ทุกตัว (body, `:param`, query) = **UUID ตัวพิมพ์เล็ก** (#616, ADR-0010 addendum 2026-10-05): client/server สร้างเป็น UUIDv7 · `tenants`/`users`/`platform_admins` ยังได้ v4 จาก `gen_random_uuid()` · server รับ UUID ตัวพิมพ์เล็ก 8-4-4-4-12 ทุก version — นอกนั้น (รวมตัวพิมพ์ใหญ่) = `400 INVALID_ID` ไม่ normalise · `Idempotency-Key` และเลขเอกสาร (`RC…`/`CN…`) ไม่ใช่ UUID |
| เงิน | ส่งเป็น **string** `"1234.50"` ไม่ใช่ float (กันปัญหา precision — ดู `01_DATABASE.md §4`) |

### 1.2 Response envelope (ตามสเปคที่อาจารย์กำหนดใน Flash Sale assignment)

```jsonc
// สำเร็จ
{ "status": "success", "data": { /* ... */ }, "meta": { "total": 120, "page": 1, "limit": 50, "totalPages": 3 } }
// sync read แบบ keyset (`?updatedSince=` บน products/customers/mechanics): ไม่มี total/totalPages (#417 — ไม่ count ทุกหน้า) ผู้อ่านตาม meta.nextCursor จนได้หน้าว่าง
// { "status": "success", "data": [ /* ... */ ], "meta": { "page": 1, "limit": 100, "nextCursor": { "updatedSince": "…", "afterId": "…" } } }

// ผิดพลาด
{ "status": "error",
  "error": {
    "code": "INSUFFICIENT_STOCK",                       // machine-readable
    "message": "สต็อกไม่พอ:\nผ้าเบรกหน้า: สต็อก 2 แต่ต้องการ 5",  // ⚠️ ข้อความไทย ตรงตัวจาก db.js
    "details": [ { "productId": "0198e3a0-1b2c-7d4e-8f50-6a7b8c9d0e12", "stock": 2, "requested": 5 } ]
  } }
```

> ⚠️ **`message` ภาษาไทยต้องคัดลอกจาก `pos/db.js` ตรงตัว ห้ามแปล/ห้ามเรียบเรียงใหม่**
> เพราะพนักงานหน้าร้านคุ้นกับข้อความเดิม และ test ของ client ผูกกับสตริงพวกนี้ (`CONTRACT.md §8`)
> `code` มีไว้ให้ client แยกเคส ส่วน `message` มีไว้ให้คนอ่าน

### 1.3 ใครเป็นเจ้าของตัวเลขเงิน

**client เป็นเจ้าของ, server เป็นผู้ตรวจ** — เพราะใบเสร็จพิมพ์ออกไปแล้วก่อนที่ request จะถึง server

* client ส่ง `subtotal` / `discount` / `total` มา
* server คำนวณซ้ำจาก `items[].qty × price` แล้ว **เทียบ**:
  * ต่างเกิน **0.01** → `409 TOTAL_MISMATCH` (แปลว่า client บั๊ก หรือมีคนยิงมั่ว)
  * ต่างไม่เกิน 0.01 → **ใช้ค่าจาก client** บันทึกลง DB
* `pointsGranted = floor(total/10)` **server คำนวณจากค่าที่ persist จริง** จึงไม่มีทางเพี้ยนตาม

> เขียน tolerance 0.01 ลง contract ให้ชัด อย่าปล่อยเป็น implicit —
> ของเดิมคือ Dart `double` + `round2(v) = (v*100).round()/100` ส่วน Postgres เป็น `NUMERIC`
> ค่าบวกจะปัดตรงกัน แต่ contract ต้องระบุไว้เผื่อเจอเคสขอบ

### 1.4 Idempotency (บังคับกับทุก write ที่เกี่ยวกับเงิน/สต็อก)

```
POST /api/v1/sales
Idempotency-Key: 9f3c…   ← client สร้าง 1 ครั้งต่อ 1 บิล และใช้ค่าเดิมทุกครั้งที่ retry
```
* ยิงซ้ำด้วย key เดิม + body เดิม → คืน response เดิม (200/201) **ห้ามตัดสต็อกซ้ำ**
* ยิงซ้ำด้วย key เดิม + body ต่าง → `409 IDEMPOTENCY_KEY_REUSED`
* เก็บใน `idempotency_keys` 24 ชม. แล้วลบทิ้ง (cron/BullMQ repeatable job)

---

## 2. ตารางสรุป — หน้าจอไหนยิงอะไร

| # | หน้าจอ (route) | READ (ตอนเปิดหน้า) | WRITE (ตอนกดปุ่ม) |
|---|---|---|---|
| 1 | **Checkout** `/` | `GET /bootstrap` (รวม products+categories+customers+mechanics+settings), `/parked-sales`, `/products?partNo=` (บาร์โค้ด) | `POST /sales` ⭐, `POST /quotes`, `POST /parked-sales`, `DELETE /parked-sales/:id`, `POST /customers` |
| 2 | **Products** `/products` | `GET /products`, `/categories`, `/products/:id/suppliers`, `/suppliers`, `/movements`, `/reports/product-sales`, `/settings` | `POST/PATCH/DELETE /products`, `POST /products/:id/adjust-stock`, `PUT/DELETE /products/:id/image` 🆕 *(2026-10-10)*, `POST/DELETE /categories`, `POST/PATCH/DELETE /suppliers` |
| 3 | **Purchase Orders** `/purchase-orders` | `GET /purchase-orders`, `GET /products` | `POST /purchase-orders`, `POST /:id/receive` ⭐, `POST /:id/cancel`, `DELETE /:id` |
| 4 | **Vehicle Search** `/vehicle-search` | `GET /products?compat=…`, `GET /categories` | — (อ่านอย่างเดียว) |
| 5 | **Customers** `/customers` | `GET /customers`, `GET /customers/:id/sales` | `POST/PATCH/DELETE /customers` |
| 6 | **Mechanics** `/mechanics` | `GET /mechanics`, `/mechanics/:id/sales`, `/credit-payments` *(2026-09-23: ยังไม่มีใน server — ดู §3.6)* | `POST/PATCH/DELETE /mechanics`, `POST /mechanics/:id/credit-payments` |
| 7 | **Returns** `/returns` | `GET /sales?search=`, `GET /sales/:id/refunded-qty`, `GET /returns`, `/settings` | `POST /returns` ⭐ |
| 8 | **Quotes** `/quotes` | `GET /quotes`, `/settings` | `POST /quotes`, `PATCH /quotes/:id`, `POST /:id/duplicate`, `POST /:id/convert`, `DELETE /:id`, `POST /quotes/purge` |
| 9 | **Reports** `/reports` | `GET /reports/summary`, `/reports/top-products`, `/reports/by-category`, `/reports/stock-value` | — |
| 10 | **Settings** `/settings` | `GET /settings` | `PATCH /settings`, `POST /backup/export`, ~~`POST /backup/import`~~ (ย้ายไป admin plane §4.1) → `POST /backup/import` กลับมาแบบ **ร้านว่างเท่านั้น** (2026-10-07, §3.10), `GET /export/:entity.csv` *(2026-09-23: CSV ยังไม่มีใน server)* |
| 11 | **Cash Drawer** `/cash-drawer` | `GET /shifts/current`, `/shifts/history`, `/reports/closing?shiftId=` | `POST /shifts/open`, `POST /shifts/close`, `POST /shifts/current/entries` |

⭐ = endpoint ที่ต้อง **transaction + idempotent + invalidate cache** (3 ตัวนี้คือหัวใจของระบบ)

> *(2026-09-23 — Phase 2)* หน้า **"รอ owner"** (08 §14) เป็นหน้าใหม่นอก 11 หน้าข้างบน: READ `GET /review-items?status=pending` ·
> WRITE `POST /review-items/:id/reviewed`, `POST /sync/discards` · หน้าจัดการเครื่องใช้ `GET/POST /devices`, `POST /devices/:id/retire` (ดู §4.2)

> ### 🆕 endpoint ที่เป็น "ของใหม่" ไม่ใช่การ port จากโค้ดเดิม
> อย่าเข้าใจผิดว่าทั้งตารางคือ behaviour parity — endpoint กลุ่มนี้ **ไม่มีในแอปวันนี้**
> ต้องคุยกันก่อนว่าจะทำจริงไหม ไม่ใช่หยิบไป implement เลย:
> `POST /sales/:id/void` (ของเดิม void เกิดอัตโนมัติตอนคืนครบบิลเท่านั้น ไม่มีปุ่ม void ตรง ๆ) ·
> `GET /customers/:id/summary` · `GET /mechanics/:id/statement` · `GET /reports/by-payment` ·
> `GET /reports/daily` · `GET /quotes/:id/pdf` · `POST /quotes/:id/convert` (ของเดิมโยนตะกร้ากลับหน้า Checkout) ·
> `GET /bootstrap` · `POST /customers` จากหน้า Checkout (ของเดิมเพิ่มลูกค้าได้จากหน้า Customers เท่านั้น)
>
> *(2026-09-23 ตรวจกับ controller:* ทำแล้ว = `POST /sales/:id/void`, `POST /quotes/:id/convert`, `GET /bootstrap`, `POST /customers` ·
> **ยังไม่มีใน server** = `GET /customers/:id/summary`, `GET /mechanics/:id/statement`, `GET /reports/by-payment`,
> `GET /reports/daily`, `GET /quotes/:id/pdf` *— ยังเป็นข้อเสนอ ไม่ใช่สัญญา)*
>
> **นอกจากนี้ `AppShell` (กรอบนำทางที่อยู่ทุกหน้า) เรียก `watchSettings()` เป็น live stream** —
> เป็น stream เดียวที่ยัง wire อยู่จริงในแอป ต้องมีที่ทางในเฟส 1 (ดู `03_ARCHITECTURE.md §2`)

---

## 3. รายละเอียดทีละหน้าจอ

### 3.1 Checkout (หน้าแรก — หน้าที่ใช้หนักที่สุด)

หน้าจอนี้คือที่ที่พนักงานอยู่ 90% ของวัน: ค้นอะไหล่ → ใส่ตะกร้า → เลือกลูกค้า/ช่าง → รับเงิน → พิมพ์ใบเสร็จ

```mermaid
sequenceDiagram
    autonumber
    participant U as พนักงาน
    participant F as Flutter
    participant N as Nginx → NestJS
    participant R as Redis
    participant Q as BullMQ
    participant D as PostgreSQL

    U->>F: เปิดหน้า Checkout
    F->>N: GET /bootstrap (If-None-Match: etag เดิม)
    N->>R: GET t:{tid}:bootstrap
    alt cache hit + etag ตรง
        N-->>F: 304 Not Modified (ไม่ส่ง body)
    else cache miss
        N->>D: SELECT products/categories/customers/mechanics/settings
        N->>R: SETEX (TTL 300s + jitter)
        N-->>F: 200 + ข้อมูลชุดเต็ม
    end
    F->>F: เก็บลง Drift (read cache)

    U->>F: พิมพ์ค้นหา "ผ้าเบรก"
    F->>F: ค้นในเครื่อง — instant ไม่ต้องยิงเน็ต

    U->>F: กดรับเงิน
    F->>N: POST /sales + Idempotency-Key
    N->>D: BEGIN → SELECT FOR UPDATE → ตัดสต็อก → INSERT → COMMIT
    N->>R: invalidate t:{tid}:products:* (หลัง COMMIT เท่านั้น)
    N->>Q: enqueue: sale.post-process
    N-->>F: 201 + ใบเสร็จ + stock ใหม่ของทุกบรรทัด
    F->>F: patch cache จาก response (ไม่ต้องยิง GET ซ้ำ)
    F->>U: แสดง Receipt modal + พิมพ์
```

**Endpoints ที่หน้านี้ใช้**

| ตอนไหน | Method + Path | หมายเหตุ |
|---|---|---|
| **เปิดหน้า** | **`GET /bootstrap`** | ⭐ รวม products + categories(พร้อมสี) + customers + mechanics + settings ใน request เดียว รองรับ `ETag` / `If-None-Match` |
| เปิดหน้า | `GET /parked-sales` | บิลที่พักไว้ (ไม่ cache — เปลี่ยนบ่อย ข้อมูลน้อย) |
| ค้นหา | `GET /products?search=` | ค้นในเครื่องจาก cache ก่อน ยิง server เฉพาะตอนหาไม่เจอ |
| **ยิงบาร์โค้ด** | **`GET /products?partNo=<exact>`** | ⭐ ต้องแยกจาก `?search=` — บาร์โค้ดคือ exact match ถ้าใช้ full-text จะได้หลายผลลัพธ์/ผิดตัว |
| เลือกลูกค้า / ช่าง | (จาก cache ในเครื่อง) | `mechanics` ต้องมี `creditBalance`, `creditLimit` ติดมาด้วย |
| **รับเงิน** | `POST /sales` | ⭐ ดูสเปคด้านล่าง |
| ใบเสร็จ → ปุ่ม `ถ่ายรูปหลักฐานสินค้า` 🆕 *(2026-10-12, ไม่บังคับ หลังจ่ายเงินแล้ว)* | `PUT /sales/:saleId/photos/:photoId?takenAt=&sortOrder=` ทีละรูป (1–5 รูป) | API build + ออนไลน์เท่านั้น · บิลต้องถึง server แล้ว (ยังมี `sale.create` ใน outbox = ปุ่ม disabled) · body รูปดิบ ≤ 3 MB จากเครื่อง `pos` · ตอบ `200` เสมอ (ครั้งแรกและ replay) · ล้ม 5xx/429/หลุด = ลองใหม่ด้วย photoId + `Idempotency-Key` เดิม · สัญญาเต็มที่ [`10_SALE_PHOTO_EVIDENCE.md §4.3`](10_SALE_PHOTO_EVIDENCE.md) — การจ่ายเงินไม่รอขั้นนี้ |
| บันทึกเป็นใบเสนอราคา | `POST /quotes` | ไม่ตัดสต็อก |
| พักบิล | `POST /parked-sales` / `DELETE /parked-sales/:id` | ไม่ตัดสต็อก |

> ### ⚠️ 3 กับดักของหน้านี้ที่เวอร์ชันแรกมองข้าม
> **1. N+1 ที่ซ่อนอยู่** — โค้ดปัจจุบันวนเรียก `catColor()` **ทีละหมวด** ถ้าแปลตรง ๆ เป็น REST
> จะกลายเป็น `1 + N` request → **`/categories` ต้องคืน `[{ name, color }]` มาพร้อมกันเลย**
> (หน้า Reports ก็มีปัญหาเดียวกัน แก้ที่เดียวได้ทั้งสองหน้า)
>
> **2. อย่าเพิ่ม request ที่ของเดิมไม่มี** — เวอร์ชันแรกใส่ `GET /reports/low-stock` และ `GET /settings`
> เข้ามาตอนเปิดหน้า ทั้งที่ของจริง low-stock คำนวณจาก list ที่โหลดมาแล้ว
> และ settings อ่านตอนพิมพ์ใบเสร็จเท่านั้น → รวมเข้า `/bootstrap` แทน
>
> **3. ช่องค้นหาปัจจุบัน instant เพราะค้นในหน่วยความจำ** (สินค้า/ลูกค้า/ช่าง ไม่มี debounce เพราะไม่ต้องมี)
> ถ้าเปลี่ยนเป็น `?search=` ยิง server ทุกตัวอักษร **UX จะแย่ลงชัดเจน** →
> นี่คือเหตุผลที่ Drift ต้องอยู่ต่อในฐานะ read cache (ดู `03_ARCHITECTURE.md §2`)

**`POST /api/v1/sales`** — endpoint ที่สำคัญที่สุดของทั้งระบบ

```jsonc
// Request
{
  "id": "0198e3a2-7c10-7a3e-9b21-4f6d2c8e1a07",                 // client สร้าง (รองรับ offline) — server ใช้เป็น natural idempotency key ด้วย
  // "receiptNo": "RC01-2569-08-0042",   ← เฟส 1 ไม่ส่ง (server ออกให้) · เฟส 2 เครื่อง pos ส่งมาได้ และ prefix/device_no ต้องตรงกับ did ของ token (ADR-0007)
  //                                       (2026-09-23: เฟส 2 D4 = pos ออก RC เอง **ทั้งออนไลน์และออฟไลน์** · ไม่ส่ง = server ออกให้เฉพาะตอน DOC_NUMBER_FALLBACK เปิด — ดูหมายเหตุข้อ 2)
  "subtotal": "1500.00",
  "discount": "100.00",
  "total": "1400.00",
  "paymentMethod": "เครดิตช่าง",
  "customerId": "0198e3a0-2c3d-7e4f-9061-7b8c9d0e1f23", "customerName": "สมชาย ยานยนต์",
  "mechanicId": "0198e3a0-3d4e-7f50-a172-8c9d0e1f2a34", "mechanicName": "ช่างเอก",
  "mechanicDelta": "-100.00",
  "overrideCreditLimit": false,   // true = คนขายกด "ยืนยัน" ใน dialog เกินวงเงินแล้ว (§8.2)
  // "paymentAccountId": "0198e3a0-4e5f-7a61-b283-9d0e1f2a3b45",   ← 🆕 2026-10-10 (บัญชีรับเงิน QR, §3.10) ไม่บังคับ · ใส่ได้เฉพาะ paymentMethod = 'โอน/QR' (วิธีอื่น = 400)
  //                                       · ไม่ใช่บัญชีของร้านนี้ (ไม่มี / ของร้านอื่น) = 400 PAYMENT_ACCOUNT_NOT_FOUND · บัญชีที่ลบแล้ว (soft delete) ของร้านนี้ = รับ
  //                                       · /sync/push sale.create ส่งได้เหมือนกัน แต่ replay ไม่ถูกปฏิเสธเพราะบัญชีเด็ดขาด: ไม่รู้จัก/ไม่ใช่ UUID/วิธีอื่น → เก็บเป็น null
  "items": [
    { "lineNo": 1, "productId": "0198e3a0-1b2c-7d4e-8f50-6a7b8c9d0e12", "partNo": "BP-1234", "name": "Front Brake Pad",
      "nameTH": "ผ้าเบรกหน้า", "qty": 2, "price": "750.00" }
  ]
}

// 201 Created — ⭐ ต้องคืน stock ใหม่ของทุกบรรทัดที่แตะกลับมาด้วย
{ "status": "success",
  "data": { "id": "0198e3a2-7c10-7a3e-9b21-4f6d2c8e1a07", "receiptNo": "RC01-2569-08-0042", "total": "1400.00",
            "pointsGranted": 140, "date": "2026-08-25T03:12:00Z",
            "shiftId": "0198e39f-f0aa-7b1c-8d2e-3f4a5b6c7d45",          // ⭐ #82 — กะที่ server ประทับให้ client คำนวณเองไม่ได้ · บิลใหม่มีค่าเสมอ (ไม่มีกะเปิด = 409 NO_OPEN_SHIFT) null ได้เฉพาะบิลเก่า/นำเข้าที่ replay
            "paymentAccountId": null,                                   // 🆕 2026-10-10 — บัญชีรับเงิน QR ที่เก็บไว้จริง (null = ไม่ใช่ โอน/QR หรือไม่ระบุ หรือ replay ที่ไม่รู้จักบัญชี) · มีใน GET /sales, /sales/:id และไฟล์ export ด้วย
            "mechanicCreditBalanceAfter": "5400.00",
            "mechanicAfter": { "id": "0198e3a0-3d4e-7f50-a172-8c9d0e1f2a34", "totalSales": "182000.00", "totalDiscount": "3100.00",   // ⭐ #82 — ครบทั้งสี่ยอดสะสม
                               "totalMarkup": "0.00", "creditBalance": "5400.00" },                 // 🔴 ไม่มี total_credit (ข้อตัดสิน #11)
            "customerAfter": { "id": "0198e3a0-2c3d-7e4f-9061-7b8c9d0e1f23", "points": 1340, "totalSpend": "58200.00" },   // ⭐ เพิ่ม (ADR-0010 ข้อ 3) — ไม่งั้น Drift ฝั่ง client ค้างค่าเก่าจนกว่า /bootstrap รอบถัดไป
            "products": [ { "id": "0198e3a0-1b2c-7d4e-8f50-6a7b8c9d0e12", "stock": 8 } ],   // ไม่มี offlineOk — เฟส 1 ยังไม่มีที่เก็บ (`sales.service.ts`), ADR-0010 ข้อ 4 · (2026-09-23: ยกเลิกถาวรแล้ว D3 — ไม่มี `offlineOk` ทั้งระบบ)
            "items": [ { "lineNo": 1, "productId": "0198e3a0-1b2c-7d4e-8f50-6a7b8c9d0e12", "costAtSale": "480.00" } ],    // ⭐ #82 — ต้นทุน ณ วันที่ขาย (ADR-0008) กู้คืนทีหลังไม่ได้
            "movements": [ { "id": "0198e3a2-7c11-7a3e-9b21-4f6d2c8e1a08", "productId": "0198e3a0-1b2c-7d4e-8f50-6a7b8c9d0e12", "partNo": "BP-1234", "name": "Front Brake Pad",   // ⭐ #82 — แถว ledger ที่บิลนี้เขียน
                             "delta": -2, "type": "sale", "note": null, "stockAfter": 8,
                             "date": "2026-08-25T03:12:00Z" } ] } }

// 409 — ของไม่พอ
{ "status": "error",
  "error": { "code": "INSUFFICIENT_STOCK",
             "message": "สต็อกไม่พอ:\nผ้าเบรกหน้า: สต็อก 1 แต่ต้องการ 2",
             "details": [ { "productId": "0198e3a0-1b2c-7d4e-8f50-6a7b8c9d0e12", "stock": 1, "requested": 2 } ] } }

// 409 — เครื่องนี้ไม่มีกะเปิดอยู่ (ทุกวิธีจ่าย: เงินสด / โอน/QR / เครดิตช่าง) — ข้อตัดสินเจ้าของร้าน 2026-09-13
{ "status": "error",
  "error": { "code": "NO_OPEN_SHIFT", "message": "No open shift" } }
```

> **หมายเหตุสำคัญ 4 ข้อ:**
> 1. `pointsGranted` **server คำนวณเอง** (`floor(total/10)`) ไม่รับจาก client
> 2. `receiptNo` — **เฟส 1 server เป็นคนออก** (จาก `doc_counters` ใต้ row lock ใน transaction เดียวกับบิล
>    ใช้ `device_no` ของ `did` ใน JWT) client ไม่ต้องส่ง · **เฟส 2 เครื่อง `pos` ออกเองได้** (ต้องออกบิลได้ตอนออฟไลน์)
>    server กันชนด้วย `UNIQUE (tenant_id, receipt_no)` ถ้าชน**ก่อนพิมพ์**ให้คืน `409 RECEIPT_NO_CONFLICT`
>    แล้ว client ออกเลขใหม่ ถ้าชนตอน `POST /sync/push` (บิลพิมพ์ไปแล้ว) ห้ามเปลี่ยนเลข → `rejected` เข้าคิว
>    reconciliation (ADR-0007)
>    ✅ รูปแบบ `RC01-2569-08-0042` **อนุมัติแล้ว** (ADR-0007, grill รอบ 2) — ยังต้องให้เจ้าของร้านเห็นใบเสร็จ
>    ตัวอย่างจริงก่อนพิมพ์ใบแรก แต่ไม่ใช่ "รูปแบบที่เสนอ" อีกต่อไป
>    🔄 **แก้ 2026-09-23 ตาม ADR-0007 addendum D4 + รอบ 3 C16 (08 §9):** เฟส 2 เครื่อง `pos` ออก RC/CN เอง
>    **ทั้งออนไลน์และออฟไลน์** (ไม่ใช่เฉพาะออฟไลน์) · server ตรวจ prefix + `device_no` ของ `did` + ช่วง 0001–9999
>    (ไม่ผ่าน = `400 DOC_NUMBER_INVALID`) แล้วยก high-water mark ใน `doc_counters` ด้วย `GREATEST` ·
>    body ไม่มีเลข → server ออกให้ **เฉพาะตอน `DOC_NUMBER_FALLBACK` เปิด** (ค่าเริ่มต้น) ปิดแล้ว = `400 DOC_NUMBER_REQUIRED`
>    (`documents/doc-number.service.ts` `resolveDocNumber`) · PO/QT/CP server ยังออกเองตลอด
> 3. **`shiftId` ไม่อยู่ใน request body** — server ประทับให้เองจากลิ้นชักที่เปิดอยู่ของเครื่องนั้น (#28)
>    ส่งมาก็ไม่อ่าน · รายงานปิดร้านคิดจาก `shift_id` ถ้ารับจาก body เครื่องหนึ่งเขียนเข้ากะของอีกเครื่องได้
>    **แต่อยู่ใน response** (#82) เพราะ client ไม่มีทางรู้ค่าที่ server ประทับ
>    🔴 **ไม่มีกะเปิด = ไม่ขาย** (ข้อตัดสินเจ้าของร้าน 2026-09-13 "ต้องเปิดกะก่อนรับเงินทุกกรณี"):
>    เครื่องที่ไม่มีกะเปิดอยู่ (ไม่เคยเปิด หรือปิดกะไปแล้ว) ได้ `409 NO_OPEN_SHIFT` ทุกวิธีจ่าย ไม่มีอะไรถูกเขียน
>    (ไม่ตัดสต็อก ไม่กินเลข RC) · **replay ไม่โดนปฏิเสธ** — บิลที่ commit ตอนกะยังเปิด ยิงซ้ำหลังปิดกะก็ยังได้ body เดิม
>    (เดิมพอร์ตจากแอปเก่าที่ขายได้โดยไม่เปิดลิ้นชักแล้วเก็บ `shift_id` เป็น null — เงินก้อนนั้นไม่เข้ารายงานปิดกะใดเลย)
> 4. **ต้องคืน `products[]` ที่สต็อกเปลี่ยนกลับมาใน response** เพื่อให้หน้า Checkout อัปเดตค่าในเครื่องได้ทันที
>    ไม่ต้องยิง `GET /products` ซ้ำ — แก้ปัญหา read-your-writes ที่ cache 5 นาที + replica lag ทำให้เห็นสต็อกเก่า
> 5. 🔴 **replay ต้องตอบ body เดิมทุก field** (#82) — ทั้งทาง `Idempotency-Key` และทาง `existingSale`
>    (ยิงซ้ำด้วย `id` เดิมแต่ key ใหม่) `existingSale` ต้อง `SELECT` `shift_id` / `sale_items` /
>    `movements` / ยอดช่าง กลับมาให้ครบ ไม่งั้นบิลที่ replay จะตอบ null ให้กับกะที่มันมีจริง
>    ทุก array เรียงลำดับแบบเดียวกับตอนเขียน (`items` ตาม `line_no`, `products`/`movements` ตามลำดับสินค้าบนบิล)

**`POST /api/v1/sales/:id/settle`** 🆕 *(2026-12-26, เจ้าของโปรเจกต์)* — คำตอบของ `POST /sales` หาย บิลนั้นบันทึกแล้วหรือยัง

ไม่มี body · ส่งด้วย **`Idempotency-Key` เดิมของบิลนั้น** — key คือทั้งตัวล็อกและป้ายปิดบิล ไม่มีนาฬิกาหรือเวลารอมาเกี่ยว

| คำขอเดิม | ตอบ |
|---|---|
| บันทึกแล้ว | `200` `{ "recorded": true, "sale": { …เหมือน GET /sales/:id รวม voided… } }` |
| มาไม่ถึง หรือล้มไปแล้ว | `200` `{ "recorded": false }` — คำตอบนี้**ใช้ key ไปแล้ว** คำขอเดิมที่มาถึงทีหลังจึงได้ `409 IDEMPOTENCY_KEY_REUSED` เสมอ |
| กำลังบันทึกอยู่ | รอแถว key 5 วินาที แล้ว `503 IDEMPOTENCY_KEY_IN_FLIGHT` — ยังไม่รู้ผล |
| key ถูกใช้กับเรื่องอื่น และไม่มีบิล id นี้ | `409 IDEMPOTENCY_KEY_REUSED` — ไม่ใช่ "ไม่ได้บันทึก" |

- หาบิลด้วย id ทุกครั้ง ไม่ตอบจากคำตอบที่เก็บไว้ จึงถูกต้องแม้ key ถูกลบไปแล้ว (24 ชม.) หรือบิลถูกยกเลิกทีหลัง
- `recorded: false` หายระหว่างทางได้เหมือนกัน แล้วเครื่องอาจเก็บบิลนั้นไว้ออฟไลน์ (ลูกค้ารับของไปแล้ว) —
  `sale.create` ของบิลเดียวกันทาง `/sync/push` จึงรับ key ต่อจาก settle ได้ (`SyncService.takeSettledKey`) บิลเข้าครั้งเดียว

### 3.2 Products (จัดการอะไหล่)

| ตอนไหน | Method + Path |
|---|---|
| รายการสินค้า | `GET /products?page&limit&search&category&sort` · *(2026-09-23: โค้ดรับ `search`, `partNo`, `category`, `updatedSince`, `afterId`, `page`, `limit` — **ไม่มี `sort`** · `products.controller.ts:45-51`)* |
| หมวดหมู่ | `GET /categories` / `POST /categories` / `DELETE /categories/:name` |
| เพิ่ม/แก้/ลบ | `POST /products` · `PATCH /products/:id` · `DELETE /products/:id` (soft delete) |
| ปรับสต็อกมือ | `POST /products/:id/adjust-stock` `{ delta, type, note }` → **clamp ที่ 0** + สร้าง movement |
| รูปสินค้า 🆕 *(2026-10-10, เจ้าของร้านขอ — หนึ่งรูปต่อสินค้า)* | `PUT /products/:id/image` — **body เป็นไฟล์รูปดิบ** (ไม่ใช่ JSON/base64) `Content-Type` = `image/jpeg` \| `image/png` \| `image/webp` สูงสุด **3 MB** (3 × 1024 × 1024 ไบต์) · `role='owner'` เท่านั้น (ไม่ใช่ = `403 OWNER_ONLY`) ไม่ต้องมี `did` · `Idempotency-Key` บังคับ — fingerprint คือ sha256 ของ**ไบต์ของรูป** (key เดิม + รูปเดิม = ตอบซ้ำ, key เดิม + รูปอื่น = `409 IDEMPOTENCY_KEY_REUSED`) · body ใหญ่ถูกอ่านเฉพาะ token เจ้าของร้านที่ verify แล้ว (`app.setup.ts`) · server ตรวจ magic bytes **ก่อน** ส่งให้ `sharp` (SVG/GIF/HEIF ไม่ถึงตัวถอดรหัสเลย) → ถอดด้วย `failOn: 'warning'` และเพดาน 40 ล้านพิกเซล → หมุนตาม EXIF → ตัด metadata ทั้งหมด (EXIF/GPS/ICC) → ย่อไม่เกิน 1024×1024 (preview, WebP q80) และ 256×256 (thumbnail, WebP q75; ไม่ขยายรูปเล็ก) → `imageKey` = 32 ตัวแรกของ sha256 ของไฟล์ preview · เขียนสองไฟล์ (ชื่อชั่วคราวแล้ว rename) **ก่อน** claim แล้วตั้ง `products.image_key` + `updated_at` ใน transaction · หลัง commit ลบไฟล์ของ key เดิม**เฉพาะเมื่อไม่มีสินค้าใดของร้าน (รวมที่ลบแล้ว) อ้างถึง key นั้น** (best effort, log เมื่อพลาด — ไม่ทำใน transaction) · ตอบ `200` + สินค้า (รูปเดียวกับ `GET /products/:id` มี `imageKey`) · ไฟล์ไม่ใช่รูปที่รับ/ถอดไม่ได้/ตัดครึ่ง = `400 PRODUCT_IMAGE_INVALID` · เกิน 3 MB = `413 PRODUCT_IMAGE_TOO_LARGE` · คิวถอดรูปเต็ม = `503 IMAGE_BUSY` + `Retry-After` (ไม่ใช่คำตัดสิน ส่งซ้ำด้วย key เดิม — §8) · สินค้าไม่มี/ของร้านอื่น = `404 PRODUCT_NOT_FOUND` (ไฟล์ที่เพิ่งเขียนถูกลบคืนถ้าไม่มีใครอ้าง)<br>`DELETE /products/:id/image` — owner เท่านั้น · `Idempotency-Key` บังคับ · `image_key = NULL` แล้วลบไฟล์หลัง commit ตามกติกาเดียวกัน · ตอบ `200` + สินค้า (`imageKey: null`) · ลบซ้ำได้ (ไม่มีรูปอยู่แล้วก็ `200`)<br>**อ่านรูปไม่ผ่าน API:** Nginx เสิร์ฟ `/img/<tenantId>/<imageKey>_t.webp` (thumbnail) และ `_p.webp` (preview) ตรงจาก volume `product-images` — **ไม่ต้องล็อกอิน** (URL เดาไม่ได้: UUID ร้าน + 128 bit ของ hash) · `Cache-Control: public, max-age=31536000, immutable` + `X-Content-Type-Options: nosniff` · GET/HEAD เท่านั้น · รูปแบบอื่นใต้ `/img/` หรือไฟล์ไม่มี = `404` · เปลี่ยนรูป = key ใหม่ = URL ใหม่ (ไม่ต้อง revalidate) |
| ประวัติสต็อก | `GET /movements?productId=&from=&to=&page=` |
| ซัพพลายเออร์ | `GET /products/:id/suppliers` · `GET /suppliers` (ทั้งร้าน — แอปดึงไปแทนที่ cache ทั้งตาราง, 2026-10-08) · `POST /suppliers` · `PATCH /suppliers/:id` · `DELETE /suppliers/:id` |
| รายงานสต็อก | `GET /reports/stock-value` |
| ยอดขายรายชิ้น | `GET /reports/product-sales?productId=&from=&to=` — #97: บิลชุดเดียวกับ summary (void เองไม่นับ, void อัตโนมัติจากคืนครบยังนับแล้วหักใบลดหนี้) |
| พิมพ์ป้าย | `GET /settings` (เอาชื่อร้านไปขึ้นบนป้าย) |

> ⚠️ **จุดที่ต้องแก้จากของเดิม:** ตอนนี้หน้า Products เรียก `salesRepo.getSales()` **โหลดบิลทั้งหมด**
> มาไล่นับว่าสินค้าชิ้นนี้ขายไปกี่ชิ้น — ร้านขายมา 2 ปีก็ต้องโหลดหมื่นบิลลงมือถือ
> **ต้องเปลี่ยนเป็น `GET /reports/product-sales`** ที่ `GROUP BY` ฝั่ง server

#### 3.2.1 AI ช่วยกรอกจากรูปสินค้า 🆕 *(2026-12-25, UX overhaul ช่วง B — โค้ด `server/src/ai/`)*

รูป 1–4 รูปของสินค้า**ชิ้นเดียว** (หลายรูป + ช่อง `compat`: 2026-12-29) → ค่าที่**เสนอ**ให้ฟอร์มเพิ่มสินค้า · ไม่เขียนอะไรลง DB ไม่เก็บรูป ไม่ log รูปหรือข้อความที่อ่านได้ ·
ค่าเริ่มต้นของระบบคือ**ปิด** (`07 §5`) · เปิดได้ 2 แบบ ใช้ทีละแบบ **ไม่สลับให้เองเมื่ออีกแบบล่ม** client ไม่เห็นความต่าง:

* ตั้ง `AI_GEMINI_API_KEY` = **Google Gemini** (`gemini-3.5-flash-lite`, 2026-12-26) — มีคีย์นี้แล้วค่า Ollama ไม่ถูกใช้
* ไม่มีคีย์นั้น แต่ตั้ง `AI_OLLAMA_URL` + `AI_OLLAMA_MODEL` = Ollama บนเครื่องของเราเอง

🔴 **แบบ Gemini รูปออกจากร้านไปที่ Google** พร้อมรายชื่อหมวดของร้าน (ตัด EXIF/GPS แล้ว และขอไม่ให้เก็บด้วย `store: false`) · โปรเจกต์ Google **แบบฟรี**:
Google อาจนำรูปและคำตอบไปปรับปรุงผลิตภัณฑ์ และอาจมีคนตรวจเปิดดู ([ข้อกำหนด](https://aistudio.google.com/docs/terms#data-use-unpaid)) ·
**ห้ามพนักงานถ่ายใบเสร็จ เอกสาร หรือคน** ถ่ายเฉพาะตัวสินค้า

**ก. `GET /ai/status`** — ล็อกอินแล้วเรียกได้ (ไม่ต้องมี `did`)

```json
{ "status": "success", "data": { "productSuggestions": true } }
```

`true` = เซิร์ฟเวอร์ตั้งค่า AI ไว้ **ไม่ได้แปลว่า AI ใช้ได้อยู่ตอนนี้** · `false` → ซ่อนปุ่มถ่ายรูปให้ AI
· `404` (เซิร์ฟเวอร์รุ่นเก่า) หรือเรียกไม่สำเร็จ → ถือว่า `false` · เรียกตอนเปิดฟอร์มก็พอ ไม่ต้อง poll

**ข. `POST /ai/product-suggestions`** — ทุก role แต่ token ต้องมี `did` (เครื่องที่ลงทะเบียนแล้ว, `pos` หรือ `backoffice`)

| | |
|---|---|
| Body: หลายรูป 🆕 *(2026-12-29)* | `Content-Type: application/json` · `{ "photos": ["<base64>", …] }` 1–4 รูปของสินค้าชิ้นเดียว (ด้านหน้า ฉลาก ด้านหลัง) · base64 ธรรมดามี `=` ท้าย ไม่มี `data:` นำหน้า ไม่มีขึ้นบรรทัด · แต่ละรูปเป็น JPEG/PNG/WebP ≤ 3 MB (หลังถอด base64) ≤ 24 ล้านพิกเซล · body รวม ≤ 8 MB (8 × 1024 × 1024 ไบต์) · รูปเสียรูปเดียว = `400` ทั้งคำขอ · ส่งให้ AI ทุกรูปในครั้งเดียว ตามลำดับ นับเป็น 1 คำขอ |
| Body: รูปเดียว (ยังใช้ได้เหมือนเดิม) | ไฟล์รูป**ดิบ** (ไม่ใช่ multipart) `Content-Type` = `image/jpeg` \| `image/png` \| `image/webp` ≤ 3 MB (3 × 1024 × 1024 ไบต์) ≤ 24 ล้านพิกเซล · ย่อด้านยาวเหลือ ≤ 1600 px ก่อนส่งแบบเดียวกับรูปสินค้า (เซิร์ฟเวอร์ย่อเหลือ 1024 px และตัด EXIF/GPS ก่อนส่งให้ AI) |
| `Idempotency-Key` | **ไม่ใช้** (ไม่เขียนข้อมูล ส่งซ้ำได้เสมอ) — ห้ามเข้า `PendingWrites`/outbox และความล้มเหลวของ route นี้ห้ามทำให้แอปเข้า Degraded |
| เวลา | ปกติ 1–4 วินาที · (Ollama) รูปแรกหลัง AI ว่างนาน (โมเดลหลุดจากการ์ดจอ) ใช้ราว 15–20 วินาที หรืออาจได้ `504 AI_TIMEOUT` — เซิร์ฟเวอร์จะให้ AI โหลดโมเดลต่อเบื้องหลังจนเสร็จ รูปถัดไปจึงเร็ว (โมเดลค้างไว้ 30 นาทีหลังรูปสุดท้าย) · เซิร์ฟเวอร์ตอบเองภายใน `AI_TIMEOUT_MS` เสมอ นับรวมคิวรูปและการอ่านหมวด · ตั้ง timeout ฝั่ง client **30 วินาที** และให้พิมพ์เองต่อได้ระหว่างรอ |
| ยกเลิก | **ตัดการเชื่อมต่อ (abort) ได้เลย** — เซิร์ฟเวอร์คืนที่ว่างและหยุด AI ทันที ส่งรูปใหม่ต่อได้โดยไม่ติด `AI_BUSY` ของรูปเดิม |

ตอบ `200`:

```json
{
  "status": "success",
  "data": {
    "name": "Toyota ATF TYPE IV 946 ml",
    "nameTH": "น้ำมันเกียร์อัตโนมัติ ATF TYPE IV ขนาด 946 ml",
    "brand": "TOYOTA",
    "category": "น้ำมัน",
    "compat": null,
    "unsure": ["nameTH", "compat"]
  }
}
```

* คีย์มีครบ 6 ตัวเสมอ · `name` / `nameTH` / `brand` / `category` / `compat` = `string | null` ชื่อเดียวกับ body ของ `POST /products`
  (`name` = ชื่ออังกฤษ) · ข้อความบรรทัดเดียว ไม่มีอักขระควบคุม · ชื่อ ≤ 100 ตัวอักษร แบรนด์ ≤ 40 `compat` ≤ 160
* `category` ตรงตัวกับชื่อหมวดของร้าน**ตามที่ `GET /categories` ให้** หรือ `null` — ไม่มีหมวดใหม่ (ส่งให้ AI เลือกไม่เกิน 60 หมวดแรก)
* `compat` 🆕 *(2026-12-29)* = รถที่ใช้ได้ (ช่อง `ใช้กับรถรุ่น`, ข้อความอิสระเหมือน `products.compat`) เช่น `Toyota Hilux Revo 2015-2020`
  · เฉพาะที่**พิมพ์อยู่บนกล่องหรือฉลาก** ไม่เดาจากตัวอะไหล่ ไม่มี = `null` · 🔴 **อยู่ใน `unsure` เสมอ** แม้มีค่า เพราะรุ่นรถผิด = ขายอะไหล่ผิด ·
  ตัดรหัสออกเข้มกว่าชื่อ: คำที่มีเลขคั่นกลางตัวอักษร (`BR8ES`) และเลข 4 หลักขึ้นไปที่ไม่ใช่ปีรุ่น (ค.ศ./พ.ศ.) ถูกตัด · เหลือแค่ชื่อแบรนด์หรือไม่มีคำที่เป็นชื่อรถเลย = `null`
  (รหัสรุ่นรถอย่าง `KUN26R` และ `MAZDA 3` บนกล่องแบรนด์ MAZDA จึงหายไปด้วย — ยอมให้ว่างดีกว่าผิด) · client รุ่นก่อนไม่อ่านคีย์นี้
* 🔴 **ถ่ายสินค้าคนละชิ้นปนกัน AI อาจไม่รู้** แล้วเอาค่ามาปนกัน (ลองกับ `gemma4:12b`: ฉลากผ้าเบรก + กระป๋องน้ำมันเครื่อง ได้ชื่อน้ำมันกับรุ่นรถของผ้าเบรก) — หน้าจอต้องบอกให้ถ่ายชิ้นเดียว
* `unsure` = ชื่อช่องที่**คนต้องตรวจ/ตอบเอง** เรียงตามลำดับข้างบน: ทุกช่องที่เป็น `null` + ช่องที่มีค่าแต่ไม่มั่นใจ
  (AI บอกเองว่าไม่แน่ใจ · ชื่อไทยที่ AI แต่งให้เพราะบนกล่องไม่มีภาษาไทย · ชื่อ**หรือแบรนด์**ที่มีคำคล้ายรหัสหรือถูกตัดรหัสออก — แบรนด์อย่าง `WD-40` จึงอยู่ใน `unsure` เสมอ ทั้ง `brand` และชื่อที่มีคำนี้) ·
  ช่องที่ไม่อยู่ใน `unsure` ก็ยังผิดได้ ให้ผู้ใช้เห็นก่อนบันทึกเสมอ
* 🔴 **ไม่มีรหัสสินค้า/บาร์โค้ดในคำตอบ และจะไม่มี** — AI อ่าน `00279-000T4` เป็น `00279-00074`; รหัสมาจากการสแกนหรือพิมพ์เท่านั้น ·
  เซิร์ฟเวอร์ตัดรหัสที่หลุดเข้ามาในชื่อและแบรนด์ออกด้วย (คำที่ AI อ่านเป็นรหัส และเลขตั้งแต่ 5 หลัก รวมที่เว้นวรรคเป็นกลุ่มอย่าง `1234 5678 9012`) · รหัสรุ่นสั้น ๆ เช่น `BR8ES` หรือเลข 3–4 หลักที่ไม่มีหน่วย อาจเหลืออยู่ได้ แต่ช่องนั้นจะอยู่ใน `unsure` · เลขไทย/ตัวเต็มความกว้างถูกแปลงเป็น `0-9`/`A-Z`
* อ่านรูปไม่ออก/ไม่ใช่สินค้า = `200` ทุกช่อง `null` ไม่ใช่ error
* รูปอยู่ในหน่วยความจำของ api เท่านั้น — ยกเว้น nginx ที่อาจพัก body ลงไฟล์ชั่วคราวระหว่างรับ แล้วลบเองเมื่อจบคำขอ (เหมือนทุก route ที่ส่งไฟล์)

Error (ข้อความไทยอยู่ใน §8.1; ทุกตัวแปลว่า "กรอกเองต่อได้"):

| HTTP | code | เมื่อไร | client ทำอะไร |
|---|---|---|---|
| 503 | `AI_DISABLED` | เซิร์ฟเวอร์ไม่ได้ตั้งค่า AI | ซ่อนปุ่ม |
| 503 | `AI_UNAVAILABLE` | AI ปิด/ต่อไม่ได้/ตอบ error/ไม่ยอมตอบ/ตอบไม่เป็นรูปแบบ/Google ไม่รับคีย์ | บอกให้กรอกเอง มีปุ่มลองใหม่ |
| 504 | `AI_TIMEOUT` | เกิน `AI_TIMEOUT_MS` (เริ่มต้น 25 วินาที) | เหมือนข้างบน |
| 503 | `AI_BUSY` + `Retry-After` | มีคำขอค้างที่ AI ครบ 2 คำขอต่อ api หนึ่งตัว (หลายรูปในคำขอเดียว = 1) · Google ตอบ 429 (ครบโควตาต่อนาทีหรือต่อวัน — `Retry-After: 60` และข้อความของตัวเอง) | รอแล้วลองใหม่ |
| 503 | `IMAGE_BUSY` + `Retry-After` | คิวถอดรหัสรูปเต็ม (§8) | รอแล้วลองใหม่ |
| 429 | `RATE_LIMITED` + `Retry-After` | เกิน 30 คำขอ/นาที/ร้าน | รอแล้วลองใหม่ |
| 400 | `PRODUCT_IMAGE_INVALID` | ไม่ใช่ JPEG/PNG/WebP, ไฟล์เสีย, `Content-Type` ผิด, ไม่มี body, JSON/base64 ผิดรูป, ไม่มีรูปหรือเกิน 4 รูป | ถ่ายใหม่ |
| 413 | `PRODUCT_IMAGE_TOO_LARGE` | รูปใดรูปหนึ่งเกิน 3 MB หรือ body JSON รวมเกิน 8 MB | ย่อรูปแล้วส่งใหม่ |
| 403 | `DEVICE_REQUIRED` | token ไม่มี `did` | ให้ลงทะเบียนเครื่อง |

**ค่าใช้จ่ายและที่ว่าง (2026-12-29):** Gemini 3 คิดรูปละไม่เกิน 1,120 token ที่ค่าเริ่มต้น ([เอกสาร](https://aistudio.google.com/docs/media-resolution)) ·
`gemini-3.5-flash-lite` แบบเสียเงิน $0.30 ต่อล้าน token ขาเข้า $2.50 ขาออก ([ราคา](https://aistudio.google.com/docs/pricing)) → คำนวณได้ราว $0.0008 ต่อคำขอที่มี 1 รูป และ $0.0018 ที่มี 4 รูป
(คำสั่ง ~410 token + คำตอบ ~140 token **วัดกับ `gemma4:12b`** ไม่ใช่ Gemini) · แบบฟรีไม่เสียเงิน ·
Ollama `gemma4:12b`: รูปละ ~268 token → 4 รูป = 1,482 token และ 3,147 เมื่อร้านมี 60 หมวดชื่อยาวสุด บวกคำตอบไม่เกิน 400 ยังอยู่ใน `num_ctx` 4096 จึงส่งครบ 4 รูปเหมือนกัน ·
โมเดลอื่นที่ใช้ token ต่อรูปมากกว่านี้ต้องวัดใหม่ก่อนเปลี่ยน

502/504 ที่ body เป็น HTML มาจาก nginx ให้ถือเหมือน `AI_UNAVAILABLE`

**ค. รายการ "รอตรวจ" เมื่อคนที่ไม่ใช่เจ้าของเพิ่มสินค้า** — `POST /products` ที่ token มี `role` ≠ `owner` เขียน
`owner_review_items` ชนิด `product_created` ใน**ทรานแซกชันเดียวกับสินค้า** (ใต้ claim ของ `Idempotency-Key` → ส่งซ้ำไม่เกิดรายการซ้ำ) ·
คำตอบของ `POST /products` และสิทธิ์สร้าง/แก้ไม่เปลี่ยน สินค้าขายได้ทันที · อ่าน/ปิดรายการด้วย `GET /review-items` และ
`POST /review-items/:id/reviewed` ตัวเดิม · `refId` = id สินค้า ·
`details` = `{ partNo, name, nameTH, category, brand, price, stock, createdBy, deviceId }` (ค่าตอนสร้าง · `price` เป็น string · **ไม่มี `cost`**) ·
การนำเข้าไฟล์สำรองไม่สร้างรายการ

> ⚠️ **ตอนนี้ยังไม่เกิดรายการนี้ในร้านจริง:** ตั้งแต่ migration `1788652803001` ทุกร้านมีบัญชีเดียวและ `users.role` เป็น `owner` ได้ค่าเดียว
> เซิร์ฟเวอร์จึงแยกพนักงานกับเจ้าของไม่ออก · รายการจะเริ่มขึ้นเมื่อมีบัญชีพนักงานเท่านั้น (เจ้าของโปรเจกต์ต้องตัดสิน)

### 3.3 Purchase Orders (ใบสั่งซื้อ + รับของ)

| ตอนไหน | Method + Path | หมายเหตุ |
|---|---|---|
| รายการ PO | `GET /purchase-orders?status=open` | |
| ดูใบเดียว | `GET /purchase-orders/:id` | *(2026-09-23: มีใน server แต่เอกสารเดิมไม่ได้ระบุ)* |
| สร้าง PO | `POST /purchase-orders` | ไม่แตะสต็อก · *(2026-09-23: เลข PO ออกในชุดของเครื่องที่เรียก จึง**ต้องมี `did`** — ไม่มี = `403 DEVICE_ROLE_FORBIDDEN`, `purchase-orders.controller.ts:72`)* |
| **รับของ** | `POST /purchase-orders/:id/receive` | ⭐ transaction: บวกสต็อก + คำนวณต้นทุนเฉลี่ยถ่วงน้ำหนัก + สร้าง movement + `status='received'` |
| ยกเลิก | `POST /purchase-orders/:id/cancel` | |
| ลบ | `DELETE /purchase-orders/:id` | ลบได้เฉพาะที่ยังไม่รับของ |

```jsonc
// POST /purchase-orders/:id/receive  → 200
{ "status": "success",
  "data": {
    "poId": "0198e3a1-4e5f-7061-b283-9d0e1f2a3b56", "status": "received", "receivedAt": "2026-08-25T04:00:00Z",
    "updated": [ { "partNo": "BP-1234", "stockAfter": 22, "costAfter": "512.73" } ],
    "unmatched": [ "XX-9999" ]        // ⚠️ ไม่ใช่ error — คือ part_no ที่ยังไม่มีในระบบ ให้ UI ถามว่าจะสร้างสินค้าใหม่ไหม
  } }
```
* **รับซ้ำไม่ได้**: ยิงซ้ำต้องได้ `409 PO_ALREADY_RECEIVED` (เช็ค status ภายใน transaction ไม่ใช่ก่อน)
* **#26 (สิ่งที่ implement จริง):** `updated[]` มี `productId` ด้วย และ response มี `movements[]` (แถว `receive` ที่เขียน, `ref_id` = PO id) ·
  PO ที่ `cancelled` รับของไม่ได้ = `409 PO_CANCELLED` · ยกเลิก/ลบ PO ที่รับของแล้ว = `409 PO_ALREADY_RECEIVED` · ยกเลิกซ้ำคืนแถวเดิม ·
  PO ที่ไม่มี (หรือของร้านอื่น) = `404 PO_NOT_FOUND` สำหรับ receive/cancel, `DELETE` ตอบ 200 เหมือน `DELETE /products/:id` ·
  part_no เดียวกันหลายบรรทัด → คิดต้นทุนทีละบรรทัดตามลำดับ (เหมือน loop ของ Dart) แต่เขียน `movements` แถวเดียวต่อสินค้า เพราะ `uq_movements_ref` ·
  ไม่มีการรับของบางส่วน (partial receipt) — รับทั้งใบตาม `po_items` เหมือนของเดิม ·
  ค่าที่ตกตรงครึ่งสตางค์พอดีปัดขึ้นตามค่าจริง (คิดเป็นสตางค์จำนวนเต็ม) **ไม่ใช่**ผลลัพธ์ float ของ Dart — เช่น 1@1.00 + 1@1.01 → server `1.01`, Dart `1.00` (ตั้งใจ ตาม `01_DATABASE.md` ที่ห้ามเงินเพี้ยนจาก float)

### 3.4 Vehicle Search (ค้นอะไหล่จากรุ่นรถ)

| Method + Path | หมายเหตุ |
|---|---|
| `GET /products?compat=vigo&search=&category=` | ค้นในฟิลด์ `compat` — ตอนนี้ client โหลดสินค้าทั้งหมดมา filter ใน Dart → ย้ายมาเป็น full-text index ฝั่ง server (`01_DATABASE.md §5.2`) · *(2026-09-23: server **ไม่มี param `compat`** — `compat` อยู่ในนิพจน์ของ `?search=` แล้ว (`SEARCH_EXPRESSION`, `products.service.ts:94`) จึงใช้ `GET /products?search=vigo&category=`)* |
| `GET /categories` | สำหรับ chip กรองหมวด |

### 3.5 Customers

| Method + Path | หมายเหตุ |
|---|---|
| `GET /customers?search=&page=` | *(2026-09-23: รับ `?updatedSince=&afterId=` แบบ keyset + `meta.nextCursor` ด้วยแล้ว สำหรับ pull ของ 08 §15 — `customers.controller.ts:38-65`)* |
| `GET /customers/:id` | *(2026-09-23: มีใน server แต่เอกสารเดิมไม่ได้ระบุ)* |
| `POST /customers` | server ออก `code` = `CUS###` (ต้อง lock กันชนตอนหลายเครื่องเพิ่มพร้อมกัน) |
| `PATCH /customers/:id` · `DELETE /customers/:id` | |
| **`GET /customers/:id/sales?page=`** | ⚠️ ของเดิมโหลดบิลทั้งหมดแล้ว filter ใน client → ต้องเป็น endpoint แยก |
| `GET /customers/:id/summary` | แต้มคงเหลือ, ยอดซื้อสะสม, ซื้อล่าสุดเมื่อไหร่ · *(2026-09-23: **ยังไม่มีใน server**)* |

### 3.6 Mechanics (ช่าง + เครดิต)

| Method + Path | หมายเหตุ |
|---|---|
| `GET /mechanics?search=` | ส่ง `creditBalance` / `creditLimit` มาด้วยเสมอ · *(2026-09-23: รับ `?updatedSince=&afterId=` keyset ด้วยแล้ว — `mechanics.controller.ts:50-54`)* |
| `GET /mechanics/:id` | *(2026-09-23: มีใน server แต่เอกสารเดิมไม่ได้ระบุ)* |
| `POST /mechanics` (`code` = `M###`) · `PATCH` · `DELETE` | |
| **`POST /mechanics/:id/credit-payments`** | ช่างมาจ่ายหนี้ — ลด `credit_balance` (clamp ที่ 0), ออกเลขใบเสร็จรับเงิน (series **CP**), ต้อง idempotent · **pos เท่านั้น** · body `{ id?, amount, paymentMethod, note?, allowOverpayment? }` — `paymentMethod` เป็น `'เงินสด'` \| `'โอน/QR'` **บังคับ** (รายงานปิดร้านต้องแยกเงินสดออกจากเงินโอน) · จ่ายเกินยอดค้างโดยไม่มี `allowOverpayment: true` = `409 CREDIT_PAYMENT_EXCEEDS_BALANCE` (§8.1) · ตอบ payment + `mechanicCreditBalanceAfter` · server แสตมป์ `shift_id` จากลิ้นชักที่เปิดอยู่ของเครื่องนั้นเอง (#24) · 🔴 เครื่องไม่มีกะเปิด = `409 NO_OPEN_SHIFT` ทั้งเงินสดและโอน ไม่มีอะไรถูกเขียน ไม่กินเลข CP (ข้อตัดสินเจ้าของร้าน 2026-09-13) — ตรวจ**หลัง** replay ด้วย `id` เดิม จึงยิงซ้ำหลังปิดกะยังได้รายการเดิม |
| `GET /credit-payments?mechanicId=&from=&to=` | *(2026-09-23: **ยังไม่มีใน server** — ไม่มี controller `credit-payments`)* |
| **`GET /mechanics/:id/sales?page=`** | ⚠️ เหมือนข้อ 3.5 — เดิม filter ใน client |
| `GET /mechanics/:id/statement?from=&to=` | ใบแจ้งหนี้: ยอดยกมา + ซื้อ + จ่าย + คงเหลือ · *(2026-09-23: **ยังไม่มีใน server**)* |

### 3.7 Returns (รับคืน / ใบลดหนี้)

```mermaid
sequenceDiagram
    participant U as พนักงาน
    participant F as Flutter
    participant N as NestJS
    participant D as PostgreSQL
    U->>F: สแกน/พิมพ์เลขที่ใบเสร็จ
    F->>N: GET /sales?search=RC01-2569-08-0042
    N-->>F: บิล + รายการ
    F->>N: GET /sales/{id}/refunded-qty
    N->>D: SUM(qty) ที่เคยคืน GROUP BY product
    N-->>F: { "0198e3a0-1b2c-7d4e-8f50-6a7b8c9d0e12": 1 }  ← เคยคืนไปแล้ว 1 (client หักลบเอง)
    U->>F: เลือกของที่จะคืน + วิธีคืนเงิน
    F->>N: POST /returns + Idempotency-Key
    N->>D: BEGIN → คืนสต็อก → คืนแต้ม/ส่วนลดตามสัดส่วน<br/>→ ลดเครดิตช่าง (เฉพาะ 'หักจากเครดิต')<br/>→ ถ้าคืนครบ = void บิลแม่ → COMMIT
    N-->>F: 201 + ใบลดหนี้
```

| Method + Path | หมายเหตุ |
|---|---|
| `GET /sales?search=<receiptNo>&page=` | ค้นบิลที่จะคืน |
| **`GET /sales/:id/refunded-qty`** | ตรงกับ `getRefundedQty()` เดิม — คืน map `productId → qty ที่**คืนไปแล้ว**` |
| `GET /sales/:saleId/photos` · `GET /sales/:saleId/photos/:photoId/{t\|p}` 🆕 *(2026-10-12)* | รูปหลักฐานตอนขายของบิลที่เลือก (แถบ thumbnail ใน `_RefundDetail`; preview โหลดเมื่อเปิดเต็มจอเท่านั้น) · ทุก role/ทุก device · `Cache-Control: no-store` · บิลไม่มีรูป/ไม่มีบิล/ร้านอื่น = `200 []` · ไบต์เป็น `image/webp` ล้วน ไม่ห่อ envelope · v1 เข้าถึงได้เฉพาะบิลใน Drift ของเครื่องนี้ · [`10 §4.4/§4.5`](10_SALE_PHOTO_EVIDENCE.md) |
| `POST /returns` | ⭐ transaction + idempotent · 🔴 **#100 (ข้อตัดสินเจ้าของร้าน 2026-09-13): คืนเป็น `'เงินสด'` ต้องมีกะเปิดอยู่** — ไม่มี = `409 NO_OPEN_SHIFT` ไม่มีอะไรถูกเขียน (ไม่คืนสต็อก ไม่กินเลข CN ไม่ auto-void) · `'โอน'`/`'หักจากเครดิต'` ไม่แตะเงินในลิ้นชัก จึงรับได้แม้ไม่มีกะ (`shift_id` null) · **`id` ที่มีอยู่แล้ว ด้วย key ใหม่ (review 2026-10-21):** บิล/วิธีคืน/บรรทัดตรงกัน = ตอบใบลดหนี้เดิม (`201`, ไม่คืนสต็อกซ้ำ — ตรวจก่อน `lockSale` จึงได้แม้บิลถูก auto-void แล้ว) · ไม่ตรง = `409 CLIENT_ID_REUSED` (เดิมชน PK เป็น 500) |
| `GET /returns?saleId=&from=&to=&page=` | ประวัติการคืน · `saleId` เป็นตัวกรองเพิ่ม (#22) สำหรับดูใบลดหนี้ของบิลเดียว |

**`POST /returns` — 201 body** = ใบลดหนี้ (`id, cnNo, saleId, receiptNo, refundSubtotal, refundDiscount,
refundTotal, refundMethod, reason, customerId, mechanicId, mechanicName, date, shiftId, items[]`)
บวกผลที่ client ต้อง patch: `saleVoided`, `products[] {id, stock}`, `customerAfter`,
`mechanicCreditBalanceAfter` และ **#82 เพิ่มอีกสอง field**

*(2026-09-23 — D4, ADR-0007 addendum:* request รับ `cnNo` (optional) ที่เครื่อง `pos` ออกเอง ตรวจแบบเดียวกับ `receiptNo`
ของ §3.1 หมายเหตุข้อ 2 · ไม่ส่ง = server ออกให้เฉพาะตอน `DOC_NUMBER_FALLBACK` เปิด — `returns.dto.ts:18,49`, `returns.service.ts:259)*

```jsonc
  "movements": [ { "id": "0198e3a5-1a20-7b3c-8d4e-5f6a7b8c9d01", "productId": "0198e3a0-1b2c-7d4e-8f50-6a7b8c9d0e12", "partNo": "BP-1234", "name": "Front Brake Pad",
                   "delta": 2, "type": "return", "note": null, "stockAfter": 10,
                   "date": "2026-08-25T04:00:00Z" } ],   // 🔴 'return' เท่านั้น — void เขียน 'void' (migration 1788652800003)
  "mechanicAfter": { "id": "0198e3a0-3d4e-7f50-a172-8c9d0e1f2a34", "totalSales": "…", "totalDiscount": "…",
                     "totalMarkup": "…", "creditBalance": "…" }   // 🔴 ไม่มี total_credit (#11)
```

> หนึ่งแถว `movements` ต่อ **หนึ่งสินค้า** ไม่ใช่ต่อบรรทัด — `uq_movements_ref` unique บน
> `(tenant_id, type, ref_id, product_id)` ใบลดหนี้ที่คืนของชิ้นเดียวกันสองราคาจึงได้แถวเดียว
> ส่วน `items[]` ได้สองบรรทัด · `items[].costAtSale` มีอยู่แล้วตั้งแต่ #22 (คัดจากบรรทัดบิลแม่)

### 3.8 Quotes (ใบเสนอราคา)

| Method + Path | หมายเหตุ |
|---|---|
| `GET /quotes?status=&from=&to=&page=` | |
| `POST /quotes` · `PATCH /quotes/:id` · `DELETE /quotes/:id` | **ไม่แตะสต็อก** · *(2026-10-03, เจ้าของ #27 ข้อ 2: `DELETE` ใบที่แปลงแล้ว = `409 QUOTE_CONVERTED_NOT_DELETABLE`)* |
| `POST /quotes/:id/duplicate` | ก๊อปปี้เป็นใบใหม่ status `open` |
| **`POST /quotes/:id/convert`** | แปลงเป็นบิลขาย → **สร้าง sale จริง (ตัดสต็อกตรงนี้)** + ตั้ง `converted_at`, `converted_sale_id` · *(2026-10-03: ยังอยู่ แต่ client ไม่เรียกแล้ว — ใช้ `POST /sales` + `quoteId` แทน ดูด้านล่าง)* |
| `POST /quotes/purge` `{ olderThanDays: 90 }` | ลบใบเก่า — งานหนัก ควรโยนเข้า BullMQ แล้วตอบ `202 Accepted` |
| `GET /quotes/:id/pdf` | (ทางเลือก) ให้ server เรนเดอร์ A4 PDF แทนที่จะเรนเดอร์บนมือถือ · *(2026-09-23: **ยังไม่มีใน server**)* |

> *(2026-09-23 ตรวจกับ `quotes.controller.ts:94-97`)* `POST /quotes`, `POST /quotes/:id/duplicate` และ `/convert`
> **ต้องมี `did`** (เลข QT ออกในชุดของเครื่อง) — ไม่มี = `403 DEVICE_ROLE_FORBIDDEN` · มี `GET /quotes/:id` ด้วย ·
> ใบเสนอราคาเป็นงาน**ออนไลน์เท่านั้น**ในเฟส 2 (E6, 08 §6)

> **จุดที่ design เดิมกำกวม:** การ "แปลงใบเสนอราคาเป็นบิล" ตอนนี้ทำโดยโยนตะกร้ากลับไปหน้า Checkout
> แล้วให้พนักงานกดขายอีกที ทำให้ถ้าปิดแอปกลางทาง ใบเสนอราคาจะค้างสถานะ
> → แนะนำให้เป็น endpoint เดียวจบ (`/convert`) จะได้ atomic
> *(2026-10-03: แก้แล้วด้วยการตัดสินของเจ้าของ #27 ข้อ 1 = (ข) — ดูกล่องถัดไป)*

> ### ✅ เจ้าของโปรเจกต์ตัดสินแล้ว (2026-10-03, #27)
> 1. **ข้อ 1 = (ข): `POST /sales` รับ `quoteId` (ไม่บังคับ)** — ตะกร้าต่างจากใบเสนอราคาได้อิสระ (แก้/ตัดบรรทัดที่ Checkout ได้)
>    server ล็อกแถว quote `FOR UPDATE` **ก่อน** แล้วตามลำดับของ sale path (ลำดับเดียวกับ `/convert`), ปฏิเสธ
>    `409 QUOTE_ALREADY_CONVERTED` (ยกเว้น `id` บิลเดียวกับที่แปลงไปแล้ว = replay บิลเดิมแบบ `existingSale`),
>    `409 QUOTE_EXPIRED`, `409 SALE_ID_REUSED` (ใบยัง open แต่ `id` บิลถูกใช้แล้ว), แล้วตั้ง quote เป็น converted +
>    `converted_sale_id` **ใน transaction เดียวกับบิล** — บิลถูกปฏิเสธ = ใบเสนอราคายัง open ·
>    ตอบเหมือน `POST /sales` ทุกช่อง + `quote { id, status, convertedAt, convertedSaleId }` (`null` เมื่อ replay หลังใบถูก purge) ·
>    ใบไม่มีอยู่ = `404 QUOTE_NOT_FOUND` ยกเว้นมีบิล `id` นี้อยู่แล้ว (retry ที่ key หาย หลัง purge) = replay บิลนั้น ·
>    **client:** "→ ขาย" แค่ใส่ใบเสนอราคาลงตะกร้า (ไม่เขียนอะไรไป server) แล้ว Checkout ส่ง `quoteId` ไปกับบิล
>    (bill id + `Idempotency-Key` ออกครั้งเดียวต่อตะกร้า เหมือนบิลปกติ) · build Drift ตั้ง converted ใน transaction ของ `saveSale`
>    · `POST /quotes/:id/convert` คงไว้ พฤติกรรมเดิม แต่ client ไม่เรียกแล้ว
>    🔴 **ยังไม่ทำ (รอเจ้าของ):** บิลที่ขายออฟไลน์จากตะกร้าใบเสนอราคา — client ใส่ `quoteId` ใน payload ของ outbox `sale.create`
>    แล้ว แต่ `/sync/push` **ยังไม่อ่าน** เพราะถ้าใบเสนอราคาชน (แปลงไปแล้ว/หมดอายุ) ตอน replay ยังไม่ได้ตัดสินว่าจะปฏิเสธบิลที่ลูกค้าจ่ายเงินแล้วหรือไม่ →
>    ขายออฟไลน์แล้วใบเสนอราคายัง open และปุ่ม "→ ขาย" ยังกดได้ = **ใบเดียวขายเป็นบิลที่สองได้** จนกว่าจะตัดสิน
>    · ตะกร้าใบเสนอราคาที่ได้ `409 QUOTE_EXPIRED` / `QUOTE_ALREADY_CONVERTED` ตอนกดขาย จะได้คำตอบเดิมทุกครั้งจนกว่าจะ "ล้างรายการ" — ข้อความไทยที่เจ้าของรับรอง 2026-10-03 บอกทางออกนี้ไว้แล้ว
>    · build Drift ไม่ปฏิเสธใบที่แปลงแล้ว/หมดอายุ (ขายได้ ไม่แตะใบที่แปลงแล้ว) — ต่างจาก server โดยตั้งใจให้เล็กที่สุด
> 2. **ข้อ 2: ห้ามลบใบที่แปลงแล้ว** — `DELETE /quotes/:id` = `409 QUOTE_CONVERTED_NOT_DELETABLE` (`details { convertedSaleId }`),
>    หน้าจอซ่อนปุ่มลบของแถวที่แปลงแล้ว · "ล้างเก่า" (`POST /quotes/purge`) ยังลบใบแปลงแล้วที่เก่าได้ตามเดิม

> **#27 (สร้างแล้ว — ดู `server/README.md` *Quotes and parked sales*):**
> * `GET /quotes?status=` รับ `open` / `expired` / `converted` ตาม `_applyFilter` ของ `quotes_screen.dart`
>   ทุกใบตอบ `isExpired` (`valid_until < now()` ตอนอ่าน) และ `isConverted` (`status = 'converted'`) ตาม `QuoteRowStatus` — ไม่เขียน status `'expired'` ลงตาราง
> * `PATCH /quotes/:id` แก้ได้แค่ `customerName` / `customerPhone` / `notes` · ส่ง `status` / รายการ / ยอดเงิน = 400 · ใบที่แปลงแล้ว = `409 QUOTE_ALREADY_CONVERTED`
> * `POST /quotes/:id/convert` body = body ของ `POST /sales` **ยกเว้น** `items` / `subtotal` / `discount` / `total` (มาจากใบเสนอราคา ส่งมา = 400) → ตอบ `{ sale, quote }` โดย `sale` คือผลของ `POST /sales` ทุกช่อง
>   ล็อกแถว quote `FOR UPDATE` ก่อน แล้วตามลำดับของ sale path · แปลงซ้ำด้วย `id` บิลเดิม = replay บิลเดิม, `id` อื่น = `409 QUOTE_ALREADY_CONVERTED` · หมดอายุ = `409 QUOTE_EXPIRED` · แปลงได้เมื่อ `!converted && !expired` ตาม `quotes_screen.dart:559` (ไม่ดู status string อื่น)
> * 🔴 **retry ของ convert ต้องใช้ `Idempotency-Key` เดิม** — ถ้าใบเสนอราคาที่แปลงแล้วถูกลบ/purge ไปแล้ว retry ด้วย key ใหม่จะได้ `404 QUOTE_NOT_FOUND` และ client ที่ถือว่า 4xx ทุกตัวคือคำตอบจะตีบิลซ้ำ · replay ผ่าน `id` บิลจะอ่าน quote ใหม่ `quote.isExpired` จึงคำนวณ ณ ตอนอ่าน (replay วันถัดไปอาจต่างจากครั้งแรกแค่ช่องนี้)

> ### ❓ คำถามถึงเจ้าของโปรเจกต์ (#27)
> 1. ~~**แปลงไม่ได้แล้วไปขายด้วย `POST /sales` = ใบเสนอราคาค้าง `open` แปลงซ้ำเป็นบิลที่สองได้.**~~ — **ตอบแล้ว 2026-10-03: (ข)** (ดูกล่องด้านบน)
> 2. ~~**ห้าม `DELETE` ใบเสนอราคาที่แปลงแล้วไหม?**~~ — **ตอบแล้ว 2026-10-03: ห้าม** (`409 QUOTE_CONVERTED_NOT_DELETABLE`)
> 3. **บิลพักของเครื่องอื่น (ในทางปฏิบัติคือ `pos` ที่ถูกถอน) ให้เครื่องใหม่เห็น/เรียกคืนได้ไหม?** ตอนนี้เห็นทั้งร้านตาม Dart
> * `DELETE /parked-sales/:id` ตอบแถวที่ลบ (การลบคือการเรียกบิลคืน — สองเครื่องเรียกพร้อมกันได้ใบเดียว อีกเครื่อง `404 PARKED_SALE_NOT_FOUND`)

### 3.9 Reports

**⚠️ หน้านี้ต้องรื้อทั้งหน้า:** ปัจจุบันโหลด `getSales()` + `getReturns()` + `getAll()` (สินค้าทั้งหมด)
มาคำนวณ KPI ใน Dart ทั้งหมด — ใช้ได้ตอนข้อมูล 100 บิล แต่พังตอน 50,000 บิล

| Endpoint ใหม่ | คืนอะไร | SQL |
|---|---|---|
| `GET /reports/summary?from=&to=` | ยอดขาย, จำนวนบิล, บิลเฉลี่ย, ยอดคืน, ยอดสุทธิ, กำไรขั้นต้น (+ `estimatedCostRows`/`unknownCostRows`) | `SUM/COUNT/AVG` บน `sales` + `returns` — #95: ทุกตัวเลขใช้บิลชุดเดียวกับรายงานปิดร้าน (void เองไม่นับ, void อัตโนมัติจากคืนครบยังนับแล้วหักใบลดหนี้), สูตรกำไรเดียวกับ §3.11, คืนสินค้าลงวันตาม `returns.date` · **บิลเฉลี่ย (`avgTicket`) = ยอดสุทธิ ÷ จำนวนบิล** ปัดเป็นบาท, 0 เมื่อไม่มีบิล (owner 2026-10-03 — เท่ากับ "เฉลี่ย/บิล" ของแอป, วันที่คืนครบทุกบิลจึงเป็น 0) |
| `GET /reports/top-products?from=&to=&limit=10` | สินค้าขายดี | `GROUP BY product_id` บน `sale_items` — #97: บิลชุดเดียวกับ summary (void เองไม่นับ, void อัตโนมัติจากคืนครบยังนับแล้วหักใบลดหนี้) |
| `GET /reports/by-category?from=&to=` | ยอดขายแยกหมวด | join `sale_items → products` — #97: บิลชุดเดียวกับ summary (void เองไม่นับ, void อัตโนมัติจากคืนครบยังนับแล้วหักใบลดหนี้) |
| `GET /reports/by-payment?from=&to=` | แยกตามวิธีชำระ (เงินสด/โอน/เครดิต) | *(2026-09-23: **ยังไม่มีใน server**)* |
| `GET /reports/daily?from=&to=` | ยอดรายวัน (กราฟ) | `GROUP BY date_trunc('day', date)` · *(2026-09-23: **ยังไม่มีใน server**)* |
| `GET /reports/stock-value` | มูลค่าสต็อกรวม = `SUM(stock × cost)` | |
| `GET /reports/low-stock` | รายการของใกล้หมด | ใช้ partial index · *(2026-09-23: รับ `?page=&limit=`)* |
| `GET /reports/closing?shiftId=` · `GET /reports/product-sales?productId=&from=&to=` | *(2026-09-23: สองตัวนี้มีใน `reports.controller.ts` ด้วย — รายละเอียดที่ §3.11 และ §3.2)* | |

**แผ่นบิลขั้นต่ำ 🆕 *(2026-10-12, รูปหลักฐานตอนขาย)*:** แตะแถวบิลล่าสุด (`_RecentRow`) → แผ่นที่มีหัวบิล (จาก `SaleWithItems` ที่แถวถืออยู่แล้ว — ไม่ยิง API เพิ่ม)
+ แถบรูปเดียวกับหน้ารับคืน: `GET /sales/:saleId/photos` และ `GET /sales/:saleId/photos/:photoId/{t|p}` (§3.7, [`10 §2.4`](10_SALE_PHOTO_EVIDENCE.md)) · ครอบเฉพาะแถวที่รายงานแสดงอยู่บนเครื่องนี้ ไม่มีการค้นบิลจาก server

> รายงานพวกนี้ **cache ได้ยาว** (TTL 5–15 นาที) เพราะไม่มีใครดูยอดขายแบบวินาทีต่อวินาที
> ถ้าข้อมูลโตมาก ค่อยทำเป็น **materialized view** refresh ทุก 15 นาทีด้วย BullMQ repeatable job

### 3.10 Settings + Backup

| Method + Path | หมายเหตุ |
|---|---|
| `GET /settings` · `PATCH /settings` | ข้อมูลร้าน, VAT, อายุใบเสนอราคา |
| `GET /payment-accounts` 🆕 *(2026-10-10, บัญชีรับเงิน QR — เจ้าของร้านขอ)* | บัญชีรับเงิน QR ที่ยังไม่ถูกลบของร้าน เรียง `sortOrder` แล้ว `created_at` · ทุกคนในร้านอ่านได้ (Checkout ใช้แสดง QR) · รูปบัญชี: `{ id, nickname, bankCode, kind: 'promptpay'\|'image', promptpayId, imageBase64, imageMime, isDefault, sortOrder, updatedAt }` — `imageBase64` เป็น base64 ล้วน ไม่มี `data:` · ไม่ cache |
| `POST /payment-accounts` 🆕 *(2026-10-10)* | สร้างบัญชี — `role='owner'` เท่านั้น (ไม่ใช่ = `403 OWNER_ONLY`) **ไม่ต้องมี `did`** (เป็นการตั้งค่า เหมือน `PATCH /settings`) · `Idempotency-Key` บังคับ · body = รูปบัญชีข้างบน (ไม่มี `updatedAt`) โดย client สร้าง `id` (UUID) เอง — `id` ซ้ำกับแถวที่มีอยู่ (แม้ลบแล้ว) = `409 CLIENT_ID_REUSED` · กติกาช่อง: `nickname` 1–40 ตัวหลังตัดช่องว่าง · `bankCode` ∈ `SCB KBANK BBL KTB BAY TTB GSB BAAC GHB KKP CIMBT UOBT LHB TISCO ICBCT OTHER` · `kind='promptpay'` ต้องมี `promptpayId` (ตัวเลขล้วน: 10 หลักขึ้นต้น 0 / 13 หลัก / 15 หลัก) ห้ามมีรูป · `kind='image'` ต้องมี `imageBase64` + `imageMime` (`image/png`\|`image/jpeg`) ห้ามมี `promptpayId` · รูปถอดแล้ว ≤ 300 KB (300 × 1024 ไบต์) และ magic bytes ต้องตรง mime · ผิดข้อใด = `400` (`BAD_REQUEST`) · บัญชีที่ใช้งานอยู่ครบ 5 แล้ว = `409 PAYMENT_ACCOUNT_LIMIT` (นับใต้ advisory lock ต่อร้าน — ส่งพร้อมกันก็ไม่เกิน 5) · `isDefault: true` = ล้างค่าเริ่มต้นของแถวอื่นใน transaction เดียวกัน · body สูงสุด **1 MB** เฉพาะ path นี้ และเฉพาะ token เจ้าของร้านที่ verify แล้ว (คนอื่นตก 100 KiB ของ Nest → `413`) · ตอบ `201` + บัญชี |
| `PATCH /payment-accounts/:id` 🆕 *(2026-10-10)* | แก้บางช่อง — owner เท่านั้น · `Idempotency-Key` · `kind` เปลี่ยนไม่ได้ (ต่างจากเดิม = `400`; จะเปลี่ยนชนิดให้ลบแล้วสร้างใหม่) · `promptpayId`/รูป ต้องตรงชนิดเดิม · `null` ในช่องของอีกชนิด = ไม่ได้ส่ง · ไม่มี/ลบแล้ว/ของร้านอื่น = `404` · ตอบ `200` + บัญชี |
| `DELETE /payment-accounts/:id` 🆕 *(2026-10-10)* | ลบแบบ soft delete (`deleted_at`) — บิลเก่ายังอ้างถึงและรายงานยังเห็นชื่อเล่น · owner เท่านั้น · `Idempotency-Key` · ลบบัญชีค่าเริ่มต้น = ร้านไม่มีค่าเริ่มต้น (client ใช้บัญชีแรกแทน) · ไม่มี/ลบแล้ว/ของร้านอื่น = `404` · ตอบ `200` + บัญชี + `deletedAt` |
| `POST /backup/export` | 🔄 *(2026-10-10, contract รูปสินค้า §4: ไฟล์ที่ได้เป็น **`.zip`** — `data.json` = JSON `sa_*` + `__meta` เดิมทุกช่อง และสินค้าที่มีรูปมี `imageKey` · `images/<imageKey>.webp` = ไฟล์ preview หนึ่งไฟล์ต่อ key · `GET /backup/jobs/:id/download` ตอบ `Content-Type: application/zip`, ชื่อไฟล์ `backup-YYYY-MM-DD.zip` · ไม่มีทางเลือก JSON แล้ว — ผู้เรียกทุกตัวในโปรเจกต์ถูกแก้ตาม)* → `202 Accepted` + `jobId` (งานหนัก เข้า BullMQ) → ~~ได้ signed URL ตอนเสร็จ~~ *(2026-09-25: ไม่ใช่ signed URL — ได้ `downloadPath` ใน `GET /backup/jobs/:id` ซึ่งต้องใช้ JWT + `did` เหมือนกัน)* · *(2026-09-23: ต้องมี `did` (F6) — ทั้งตัวนี้และ `GET /backup/jobs/:id` ไม่มี = `403 DEVICE_ROLE_FORBIDDEN`, `backup.controller.ts:53,86`)* |
| ~~`POST /backup/import`~~ | **ย้ายไป admin plane แล้ว** → `POST /platform/tenants/{id}/import` (ดู §4.1) |
| `POST /backup/import` 🆕 *(2026-10-07, เจ้าของโปรเจกต์ตัดสิน — ADR-0005 แก้ข้อ 5)* | เจ้าของร้านนำเข้าไฟล์สำรองเข้า**ร้านตัวเอง** (หน้าตั้งค่า → สำรอง/กู้คืน → กู้คืนข้อมูล บน API build) · tenant มาจาก JWT เท่านั้น · `role='owner'` **และ** ต้องมี `did` (เหมือน export) · ใช้ `TenantImportService` ตัวเดียวกับ §4.1: pre-flight เดียวกันทุกข้อ (งาน import ค้าง `409 IMPORT_IN_PROGRESS`, ไฟล์จากแอปเดิม/id ไม่ใช่ UUID `400 INVALID_ID`, ไฟล์เสีย `400`) → `202` + `jobId` · **ไม่มี query = ร้านว่างเท่านั้น** (มีบิลแล้ว `409 TENANT_NOT_EMPTY`) · **`?mode=replace&confirmShopName=<ชื่อร้าน>` = แทนที่ข้อมูลทั้งร้าน** — ชื่อร้านต้องตรง `settings.shop_name` (ไม่มีแถว settings ใช้ `tenants.shop_name`; ตัดช่องว่างหัวท้าย + NFC) ไม่ตรง `400 CONFIRM_SHOP_NAME_MISMATCH` · worker ทำใน transaction เดียว (REPEATABLE READ): เขียนสำเนาข้อมูลเดิม (รูปเดียวกับ export — 🔄 2026-10-10 เป็น `.zip` มีรูปสินค้าด้วย) ไว้ที่ `$EXPORT_DIR/<tenant>/pre-import/<jobId>.zip` (volume `exports`, **ไม่ถูก prune เลย** — มีรูปสินค้าทั้งร้านด้วย; PDPA: ระยะเก็บเจ้าของร้านตัดสิน) → ลบข้อมูลร้าน → เขียนข้อมูลจากไฟล์ — ล้มตรงไหนย้อนทั้งหมด · `?jobId=<uuid>` (ไม่บังคับ) ให้ client ตั้งชื่องานเอง เพื่อตามงานต่อได้เมื่อคำตอบหาย (ซ้ำ = `409 IMPORT_JOB_EXISTS`) · body สูงสุด 10 MiB เท่า §4.1 · 🆕 *(2026-10-10, contract รูปสินค้า §4)* **รับไฟล์ `.zip` ของ export ด้วย** — ส่งดิบ `Content-Type: application/zip` (หรือ `application/x-zip-compressed`) สูงสุด **200 MB** เฉพาะ token ที่ verify แล้ว (สตรีมลงดิสก์ ไม่บัฟเฟอร์ในหน่วยความจำ; Nginx เปิด `client_max_body_size 200m` เฉพาะ location นี้กับ import ของ §4.1) · ตรวจโครงสร้างก่อนสร้างงาน: ไม่เกิน 20,000 รายการ, ขนาดหลังแตกรวมไม่เกิน 1 GB, `data.json` ไม่เกิน 10 MiB, รูปละไม่เกิน 3 MB, ห้าม path แบบ absolute/`..`, ห้ามเข้ารหัส, ชื่อซ้ำไม่ได้ — **มีไฟล์อื่นนอกจาก `data.json` กับ `images/<32 hex>.webp` = ปฏิเสธทั้งไฟล์** · ผิดข้อใด = `400 BACKUP_ZIP_INVALID` · worker นำแต่ละรูปผ่าน pipeline เดียวกับ `PUT /products/:id/image` (สร้าง thumbnail ใหม่, คำนวณ key ใหม่, เขียนไฟล์) ก่อนเปิด transaction · สินค้าที่ `imageKey` ไม่มีรูปใน zip หรือรูปที่ sharp ปฏิเสธ = ไม่มีรูป (`NULL`) — นับใน `images: {imported, missing, rejected}` ของผลงาน · หลัง commit ลบไฟล์รูปของร้านที่ไม่มีสินค้าอ้างและเก่ากว่างานนี้ (รูปของข้อมูลที่ถูกแทนที่) · JSON แบบเดิมยังรับเหมือนเดิมทุกอย่าง (ไม่มีรูป) · ไม่มี `Idempotency-Key` · `audit_log` action `backup.imported` (`user_id` = เจ้าของร้าน; `after` = `mode`, `deleted`, `inserted`, `preImportExport`, `docCounters`, tombstone) · ทุก import (ทั้งสองทาง) ยก `doc_counters` ขึ้นถึงเลขเอกสารรูปแบบของ server ในไฟล์ (`RC01-2569-10-0042`) ตามเครื่อง `device_no` ของร้าน — เลขแบบแอปเดิม (`RC90003021E869`) ข้าม |
| `GET /backup/import/{jobId}` 🆕 *(2026-10-07)* | สถานะงาน import ของร้านตัวเอง — รูปเดียวกับ `GET /platform/tenants/{id}/import/{jobId}` (`error` เป็นข้อความเทคนิคภาษาอังกฤษ — แอปไม่แสดง แสดงข้อความไทยแทน) · job ของร้านอื่น = `404` |
| `GET /backup/jobs/:id` | เช็คสถานะงาน export (tenant plane, tenant JWT) · *(2026-09-25: `data`/`result` ตอนเสร็จ = descriptor เล็ก `{sizeBytes, sha256, exportedAt, recordCounts, downloadPath}` เท่านั้น — **ไม่มี snapshot ฝังมาแล้ว**)* |
| `GET /backup/jobs/:id/download` 🆕 *(2026-09-25)* | stream ไฟล์ snapshot `sa_*` + `__meta` (`application/json`, `Content-Disposition: attachment`) · ต้องมี `did` · job ต้องเป็นของ tenant ใน token (ไม่ใช่ = `404`) · ยังไม่เสร็จ/job หรือไฟล์หมดอายุ (~1 ชม.) = `404 NOT_FOUND` |
| `GET /platform/tenants/{id}/import/{jobId}` | เช็คสถานะงาน **import** (#239) — คนละ endpoint กับแถวบน: import อยู่ admin plane (platform admin token, ไม่มี `tid`) ไม่ใช่ tenant plane เหมือน export — ดู §4.1 |
| `GET /export/products.csv` `?…` | CSV — ทุกช่องผ่าน `csvSafe()` กัน formula injection · *(2026-09-23: **ยังไม่มีใน server**)* |

> ### ⚠️ ทำไม import ถึงไม่ใช่ปุ่มของร้านอีกต่อไป (ADR-0005)
> เดิมออกแบบให้ `owner` + PIN กดเองได้ ซึ่ง**ขัดกับ ADR-0005** ที่ประกาศว่า
> **ระบบไม่มีการย้อนข้อมูลรายร้าน** — ถ้าเจ้าของร้านอัปโหลดไฟล์เมื่อวานทับของวันนี้ได้
> นั่นคือ restore รายร้าน แค่เรียกชื่ออื่น และเป็น endpoint ที่อันตรายที่สุดในระบบ
>
> **การนำเข้าข้อมูลมีเหตุผลเดียวที่ยังจำเป็น: ตอน onboard ร้านใหม่** (ย้ายข้อมูลจากแอปเดิมเข้ามา
> ครั้งแรก — ดู `01_DATABASE.md` §9) จึงย้ายไปเป็น **`POST /platform/tenants/{id}/import`**
> ของ admin plane และ **ต้องปฏิเสธถ้า tenant นั้นมีบิลอยู่แล้ว** → เป็นเครื่องมือ provisioning
> ไม่ใช่เครื่องมือ restore
>
> ร้านยังกด **export** เก็บไฟล์เองได้ตามเดิม (นั่นคือประกันของร้าน) แค่กด import ทับเองไม่ได้
>
> **2026-10-07 (เจ้าของโปรเจกต์ตัดสิน):** เจ้าของร้านนำเข้าไฟล์เองได้ที่ `POST /backup/import` — และ**แทนที่ข้อมูลทั้งร้านได้** ด้วย `?mode=replace` + พิมพ์ชื่อร้านยืนยัน โดย server เก็บสำเนาข้อมูลเดิมเป็นไฟล์ก่อนลบ (ADR-0005 แก้ข้อ 5 — ข้อนี้แก้ข้อสรุป "ไม่มี restore รายร้าน" ของ ADR นี้สำหรับเจ้าของร้าน)
> กฎ "ร้านว่างเท่านั้น" ตัวเดิมของ provisioning ใช้ทั้งชุด จึงยังไม่ใช่ restore ย้อนเวลา (ADR-0005 แก้ข้อ 5)

### 3.11 Cash Drawer (เปิด-ปิดกะ)

| Method + Path | หมายเหตุ |
|---|---|
| `GET /shifts/current` | กะที่ active + รายการเงินเข้า-ออก |
| `POST /shifts/open` `{ startingCash }` | ~~เปิดกะวันเดิมซ้ำ → คืนกะเดิม; เปิดวันใหม่ → archive กะเก่าก่อน~~ · 🔄 **แก้ 2026-09-23 ตาม 08 §11 (E7) และ `shifts.service.ts:166-250`:** body `{ id?, startingCash }` · `id` ที่มีอยู่แล้ว + `startingCash` เท่าเดิม → คืนกะนั้นไม่ archive · `id` ที่มีอยู่แล้วแต่ `startingCash` ต่าง → `409 CLIENT_ID_REUSED` `details: {type:'shift.open', id}` (ไม่คืนกะของอีกลิ้นชัก) · มีกะ active อื่นของเครื่องนี้ → archive (ไม่ได้นับเงิน = `auto_archived` + รายการตรวจ `shift_uncounted`) แล้วเปิดกะใหม่ — **หลายกะต่อวันได้** · 🔄 **แก้ 2026-09-25 (owner):** ไม่มี `openedAt` ในบอดี้ออนไลน์ — server ใช้ `now()` เสมอ (08 §10); `openedAt` เป็นฟิลด์ของ op `shift.open` ใน `/sync/push` เท่านั้น |
| `POST /shifts/close` `{ physicalCash }` | บันทึกเงินที่นับได้จริง · ปิดซ้ำ = `409 SHIFT_ALREADY_CLOSED` (§8.1) |
| `POST /shifts/current/entries` `{ type, amount, note }` | ปิดกะแล้วยิงมาต้องได้ `409` + ข้อความไทย `ลิ้นชักปิดแล้ว…` · *(2026-09-23: body รับ `id?` และ `createdAt?` เพิ่ม — `shifts.controller.ts:117-126`)* · **`id` ที่มีอยู่แล้ว ด้วย key ใหม่ (review 2026-10-21):** `type` + `amount` ตรง = ตอบรายการเดิม (`201`, แม้ปิดกะแล้ว) · ไม่ตรง = `409 CLIENT_ID_REUSED` — กติกาเดียวกับ `POST /shifts/open` (เดิมชน PK เป็น 500) |
| `GET /shifts/history?page=` | |
| **`GET /reports/closing?shiftId=`** | ⭐ รายงานปิดร้าน — ดูสูตรเต็มด้านล่าง |

**สูตรเงินสดที่ควรมีในลิ้นชัก** (คัดจากโค้ดจริง — เวอร์ชันแรกของเอกสารนี้เขียนตกไป 1 พจน์):

```
เงินสดที่ควรมี = เงินตั้งต้น (starting_cash)
               + ยอดขายที่รับเป็นเงินสด
               + ยอดที่ช่างมาจ่ายหนี้เป็นเงินสด      ← 🔴 พจน์ที่มักลืม
               − ยอดคืนเงินที่จ่ายเป็นเงินสด
               + เงินเข้าอื่น ๆ (drawer_entries type='in')
               − เงินออกอื่น ๆ (drawer_entries type='out')
ส่วนต่าง       = เงินที่นับได้จริง (physical_cash) − เงินสดที่ควรมี
```

> **ถ้าลืมพจน์ "ช่างจ่ายหนี้เงินสด" ลิ้นชักจะแสดงว่า "ขาด" ทุกวัน** เท่ากับยอดที่ช่างมาจ่าย
> ซึ่งจะทำให้พนักงานเลิกเชื่อรายงานปิดร้านไปเลย (โค้ดปัจจุบันบวกไว้ถูกแล้ว)

> **#30 — สิ่งที่ `GET /reports/closing?shiftId=` ตอบ:** `startingCash, cashSales, cashCreditPayments, cashRefunds,
> drawerIn, drawerOut, expectedCash, physicalCash, variance` + `grossProfit, estimatedCostRows, unknownCostRows`
> (`physicalCash`/`variance` เป็น `null` จนกว่าจะปิดกะ) · ทุกพจน์กรองด้วย `shift_id` + วิธีจ่าย `'เงินสด'` ของเอกสารนั้น ๆ ·
> บิลที่ **void เอง** ไม่นับ ส่วนบิลที่ void อัตโนมัติจากการคืนครบยังนับ แล้วใบลดหนี้หักออก (ไม่หักซ้ำ) ·
> กำไรขั้นต้น = `(Σ sales.total − Σ refund_total) ÷ (1 + tax_rate/100) − ต้นทุน` ใช้ `cost_at_sale` ก่อน
> fallback `products.cost` เฉพาะแถว NULL (ADR-0008)
>
> **ข้อจำกัดที่รู้แล้ว (#30):**
> (ก) ~~void เอง (`POST /sales/:id/void`) บิลของกะที่ปิดไปแล้ว ทำให้รายงานของกะที่ปิดแล้วนั้นเปลี่ยน และลิ้นชักปัจจุบันไม่แสดงเงินออก~~ — **ปิดแล้วโดย #94** (ข้อตัดสินเจ้าของร้าน 2026-09-13, ทางเลือก A): void ได้เฉพาะบิลของกะที่เปิดอยู่ของเครื่องนั้น นอกนั้น `409 SALE_NOT_IN_OPEN_SHIFT` แล้วออกใบลดหนี้แทน ซึ่งลงกะปัจจุบัน รายงานกะที่ปิดแล้วจึงไม่เปลี่ยนย้อนหลัง · ⚠️ ใบลดหนี้เงินสดออกได้**เฉพาะตอนมีกะเปิดอยู่** — ถ้าปิดลิ้นชักวันนี้ไปแล้วจะได้ `409 NO_OPEN_SHIFT` และกดเปิดกะซ้ำวันเดียวกันไม่ช่วย (`POST /shifts/open` คืนกะที่ปิดแล้วของวันนี้) **คืนเงินสดได้อีกทีเมื่อเปิดกะวันถัดไป** (เจ้าของร้านรับผลนี้ตอนเลือกทางเลือก A) *(🔄 2026-09-23: ประโยคนี้ถูกแทนโดย 08 §11 E7 — หลายกะต่อวัน `POST /shifts/open` หลังปิดกะเปิดกะใหม่ได้เลย ใบลดหนี้เงินสดไม่ต้องรอพรุ่งนี้)* ส่วนคืนแบบ `'โอน'` ยังทำได้ (ข้อ (ข) ข้างล่าง, #100) · ⚠️ กะที่ไม่เคยปิดและไม่เคย archive (ไม่มีใครกดเปิดกะวันถัดไป) ยังนับว่าเปิดอยู่ บิลเก่าหลายวันในกะนั้นจึงยัง void ได้
> (ข) ~~`POST /returns` ตอนไม่มีกะเปิด แสตมป์ `shift_id` เป็น null ยอดคืนเงินนั้นจึงไม่อยู่ในรายงานปิดร้านใดเลย~~ — **ปิดแล้วสำหรับเงินสดโดย #100** (ข้อตัดสินเจ้าของร้าน 2026-09-13, ทางเลือก A เฉพาะเงินสด): คืนเป็น `'เงินสด'` โดยไม่มีกะเปิด = `409 NO_OPEN_SHIFT` ไม่มีอะไรถูกเขียน — ตรวจหลัง guard ของบิล (`SALE_VOIDED`, `REFUND_METHOD_NOT_ALLOWED`, `RETURN_PRICE_MISMATCH`, `OVER_REFUND`) และอ่านลิ้นชัก `FOR SHARE` (ปิดกะรอใบลดหนี้เงินสดที่กำลังทำ) · replay ด้วย `Idempotency-Key` เดิมหลังปิดกะยังได้ผลเดิม · ⚠️ `'โอน'`/`'หักจากเครดิต'` ยังรับได้โดยไม่มีกะ และแสตมป์ `shift_id` null — ไม่กระทบเงินสดที่ควรมี แต่หักเข้า `grossProfit` ของกะนั้น จึงอ่านลิ้นชัก `FOR SHARE` เช่นกัน (ปิดกะรอใบลดหนี้ทุกวิธีที่กำลังทำ รายงานกะที่ปิดแล้วไม่เปลี่ยนย้อนหลัง)

> ⚠️ **บั๊กที่จะโผล่ทันทีตอนมี 2 เครื่อง:** ตอนนี้รายงานปิดกะคำนวณจาก "บิลทั้งหมดที่เวลาอยู่ในช่วงกะ"
> ซึ่งข้ามเครื่องกันไม่ได้และข้ามเที่ยงคืนไม่ได้
> → นี่คือเหตุผลที่ `01_DATABASE.md` เพิ่ม `sales.shift_id` / `returns.shift_id`

---

## 4. API Catalogue เต็ม

### 4.1 Admin plane (ADR-0002) — ไม่ใช่ API ของร้าน

อยู่ใต้ **`/platform/*`** ไม่ใช่ `/api/v1/*` — auth คนละ audience (`aud: "platform"`, **ไม่มี `tid`**)
guard ของ `/platform/*` ปฏิเสธ token ที่ `aud != "platform"` เสมอ **ไม่มี role ของร้านไหนเรียกได้
แม้แต่ `owner`** (ADR-0002) — ร้านแต่ละ tenant เป็นคนละเจ้าของกันจริง ข้ามร้านมาเห็นกันไม่ได้เด็ดขาด

> 🔄 **แก้ 2026-09-23 ตามโค้ด:** path จริงคือ **`/api/v1/platform/*`** (global prefix ครอบด้วย — `app.setup.ts:21,120`;
> Nginx `location /api/v1/platform/`) ไม่ใช่ `/platform/*` ที่ root · path ในตารางด้านล่างเขียนแบบย่อ ·
> เพิ่มชั้น IP allowlist (#270): Nginx ให้เฉพาะ loopback และ guard ตรวจ `PLATFORM_ADMIN_IPS` — IP อื่น = `403 PLATFORM_IP_FORBIDDEN`
> (`platform-auth.guard.ts:60`) · คอลัมน์ *Idempotent* ✔ ข้างล่าง **ยังไม่มี `Idempotency-Key` ในโค้ด** ของ platform controller ใดเลย
> (import กันซ้ำด้วย `409` เมื่อมีงาน import ค้างอยู่แล้ว — `tenant-import.service.ts:861`) · enrolment code ของเครื่อง `pos` แรกที่
> `POST /platform/tenants` คืนมา อายุ **7 วัน** (`platform-tenants.service.ts:147`) ไม่ใช่ 15 นาทีแบบ `POST /devices`
> · 🔴 **แก้ 2026-09-27 (#443 PR2):** `{id}` ที่ไม่ใช่ UUID เคยหลุดไป Postgres ตรง ๆ แล้วได้ `22P02` → **500**
> ไม่ใช่ `400` — แก้แล้วทั้ง `PATCH /platform/tenants/{id}/status` (บั๊กเดิม) และ endpoint ใหม่สองตัวข้างล่าง
> (`400 INVALID_TENANT_ID`, ตรวจก่อนแตะ Postgres เสมอ)

| Method | Path | Auth | Idempotent | หมายเหตุ |
|---|---|---|---|---|
| POST | `/platform/auth/token` | – | – | login ของ platform admin (ตาราง `platform_admins` แยกจาก `users`) — JWT ที่ได้ `aud: "platform"` ไม่มี `tid` |
| POST | `/platform/tenants` | platform admin | ✔ | สร้างร้านใหม่ (ADR-0001) **ทรานแซกชันเดียว** ต้องได้ครบ: แถวใน `tenants` (`status='active'`) + `users` แถวแรก `role='owner'` + `settings` 1 แถว + seed หมวดหมู่/หน่วยนับ + device แรก `role='pos'`, `device_no=1` — ล้มข้อใดข้อหนึ่งต้อง rollback ทั้งหมด ห้ามมี tenant ที่ไม่มี owner หรือไม่มี settings · 🔴 **#443 PR3 (2026-09-27):** ไม่รับ `ownerPassword` แล้ว — ส่งมา (ค่าอะไรก็ตาม) = `400 OWNER_PASSWORD_NOT_ACCEPTED` ก่อน argon2/ก่อนเปิดทรานแซกชัน · server สุ่ม**รหัสผ่านชั่วคราว** 16 ตัว (CSPRNG, ไม่มี `0 O 1 l I`) คืนใน response **ครั้งเดียว** เป็น `tempPassword` + `tempPasswordExpiresAt` (**7 วัน**) · เก็บแค่ hash, owner ถูกตั้ง `must_change_password=true` · ไม่ลง log/`audit_log` |
| PATCH | `/platform/tenants/{id}/status` | platform admin | ✔ | เปลี่ยน `active`/`suspended`/`closed` (ADR-0003) — **ต้องล้าง cache `t:{tid}:status` ทันที** ไม่งั้นการระงับจะช้าเท่า TTL ของ cache นั้น · **`closed` เป็นสถานะสุดท้าย** (เจ้าของโปรเจกต์ตัดสิน 2026-10-03, #443): ร้านที่ปิดแล้ว → `409 TENANT_CLOSED` ทุกปลายทาง (รวม closed → closed) ไม่แตะแถว/`audit_log`/cache · ไม่พบร้าน → `404` |
| POST | `/platform/tenants/{id}/import` | platform admin | ✔ | นำเข้า snapshot `sa_*` + `__meta` ตอน **onboard ร้านใหม่เท่านั้น** (ADR-0005) — **ต้องปฏิเสธถ้า tenant นั้นมีบิลอยู่แล้ว** ไม่ใช่ทาง restore ย้อนเวลา · ย้ายมาจาก `POST /backup/import` เดิม · **ตอบ `202 Accepted` + `jobId` (#239, ไม่ใช่ `201` อีกต่อไป)** — pre-flight (`01_DATABASE.md §9` ข้อ 2) รันแบบ synchronous ก่อนตอบ ไฟล์เสีย 400/409 ทันที ส่วนการเขียนจริงเป็น BullMQ job (`QUEUE_TENANT_IMPORT`, แยกจาก `QUEUE_BACKUP` ที่ export ใช้ — เหตุผลใน `server/README.md` §*Tenant import*) · 🆕 *(2026-10-10)* รับ `.zip` ของ export (`Content-Type: application/zip`, ≤ 200 MB สำหรับ platform token ที่ verify แล้ว) ตามกติกาเดียวกับ `POST /backup/import` §3.10 — Nginx location ของ path นี้ทำซ้ำ allowlist ของ `/api/v1/platform/` ทุกบรรทัด |
| GET | `/platform/tenants/{id}/import/{jobId}` | platform admin | – | สถานะงาน import (#239) — `queued\|running\|succeeded\|failed` + `tombstones`/`droppedSuppliers` ตอนสำเร็จ หรือ `error` ตอนล้ม อ่านจากตาราง `import_jobs` โดยตรง ไม่ผ่าน `GET /backup/jobs/:id` (ตัวนั้นอยู่ tenant plane ใช้ tenant JWT — platform admin ไม่มี token แบบนั้น) |
| GET | `/platform/tenants` | platform admin | – | รายชื่อร้าน (platform ops เท่านั้น) |
| POST | `/platform/tenants/{id}/devices/{deviceId}/enrol-code` | platform admin | – | **#443 PR2:** ออก enrolCode ใหม่ให้ device ที่**ยังไม่เคยผูกเครื่องเลย** (`token_hash IS NULL AND retired_at IS NULL`) — คืน `200 {deviceId, enrolCode, enrolExpiresAt}` (โค้ดเห็นครั้งเดียวตอนตอบ ไม่ลง log/`audit_log`) · โค้ดใหม่ทำให้โค้ดเก่าใช้ไม่ได้ทันที (`UPDATE` แถวเดียวกัน) · อายุ **7 วัน** เท่ากับ enrolCode แรกจาก `POST /platform/tenants` (owner ตัดสิน 2026-09-27, Q3) · device ที่ผูกแล้วหรือ retire แล้ว → `409 DEVICE_ALREADY_ENROLLED` · ไม่มี device นั้นในร้านนี้ → `404 DEVICE_NOT_FOUND` · `{id}` ที่ไม่ใช่ UUID → `400 INVALID_TENANT_ID` (ก่อนแตะ Postgres) |
| POST | `/platform/tenants/{id}/devices/{deviceId}/replace` `{force?, note?, label?}` | platform admin | – | **#476 (ทางหนีไฟของ ops ไม่ใช่ฟีเจอร์หน้าร้าน):** ร้านที่เครื่องที่ผูกไว้เครื่องสุดท้ายหาย (ล้างเบราว์เซอร์/เครื่องหาย) เข้า `/devices` ไม่ได้อีก (ต้องมี `did`) และ `enrol-code` ด้านบนไม่ยอมแตะเครื่องที่ผูกแล้ว → endpoint นี้ **ปลดเครื่องที่หาย + สร้างเครื่องแทน** ในทรานแซกชันเดียว: role เดิม, `device_no` = max+1 ของทุกแถว (**ได้เลขใหม่เสมอ** F8), label เดิมถ้าไม่ส่ง, คืน `200 {retiredDeviceId, retiredAt, device:{id,label,role,deviceNo}, enrolCode, enrolExpiresAt}` (โค้ด 8 ตัว อายุ 7 วัน เห็นครั้งเดียว ไม่ลง log/`audit_log`) · ลำดับล็อก: advisory `devices:{tid}` (ตัวเดียวกับ `POST /devices`) → แถว device `FOR NO KEY UPDATE` → กะ `FOR UPDATE` · ปฏิเสธ: กะยังเปิด → `409 DEVICE_HAS_OPEN_SHIFT`, `unsynced_ops > 0` → `409 DEVICE_HAS_UNSYNCED_OPS` — เว้นแต่ส่ง `force: true` + `note` (ไม่มี note → `400`): กะที่เปิดค้างถูก archive แบบ `auto_archived` (ไม่นับเงิน — platform admin นับลิ้นชักไม่ได้) + review item `shift_uncounted`, รายการค้างส่ง → review item `device_force_retired` · เครื่องที่ไม่เคยผูก → `409 DEVICE_NOT_ENROLLED` (ใช้ `enrol-code` แทน ไม่เผาเลขเครื่อง) · retire แล้ว → `409 DEVICE_ALREADY_RETIRED` · ไม่มีในร้านนี้ → `404 DEVICE_NOT_FOUND` · audit `device.retire` (`forced`/`note`/`replacedBy`) + `device.create` (`replaces`) มี `platform_admin_id` · **ไม่ idempotent** เหมือน route platform อื่น: คำตอบหาย → ใช้ `enrol-code` กับเครื่องแทน (ยังไม่เคยผูก) · CLI: `devices:replace <tenantId> <deviceId> --user <admin> [--label …] [--force --note …]` |
| GET | `/platform/tenants/{id}` | platform admin | – | **#443 PR2:** รายละเอียดร้านเดียว — `{tenant, owner, devices:[{id,label,role,enrolled,enrolExpiresAt,retiredAt}], importJobs:[20 งานล่าสุดจาก `import_jobs`]}` · `owner` (#443 UX pass 2026-10-03) = `{username, displayName, mustChangePassword, tempPasswordExpiresAt, passwordChangedAt}` ของ user ที่ active ของร้าน หรือ `null` — **ไม่มี `password_hash` และไม่มีรหัสชั่วคราว** · งานนำเข้ามี `result` (`{tombstones:{products,customers,mechanics}, droppedSuppliers}`) + `started_at`/`finished_at` · `enrolExpiresAt` คืนค่าจริงแม้หมดอายุแล้ว (เห็นได้ว่า "ยังไม่ผูก + โค้ดหมดอายุ" → ออกโค้ดใหม่) และเป็น `null` หลังผูกเครื่อง · `devices` ไม่มี `token_hash`/`enrol_code_hash` เลย · `{id}` ที่ไม่ใช่ UUID → `400 INVALID_TENANT_ID` · ไม่พบร้าน → `404` · **404 ก็ลง audit (เจ้าของโปรเจกต์ตัดสิน 2026-10-03 — สัญญาณการสุ่มหา):** ร้านไม่พบ → 1 แถว `platform.tenant.read_not_found` (`tenant_id` = `00000000-0000-0000-0000-000000000000`, `entity='tenants'`, `entity_id` = id ที่ขอ, `after: {outcome:'not_found'}`) เขียนบน `ADMIN_DATA_SOURCE` (autocommit) **ก่อน** throw จึง commit เอง · `400` (id/limit/cursor ผิดรูป) **ไม่ลง audit** · best-effort เหมือนกัน |
| POST | `/platform/tenants/{id}/owner/temp-password` | platform admin | – | **#443 PR3:** owner ลืมรหัส (หลังทีม**ยืนยันตัวตนนอกระบบ** — โทร/อีเมลกลับไปที่ข้อมูลที่บันทึกไว้ตอนเปิดร้านเท่านั้น) → `200 {tenantId, ownerUsername, tempPassword, tempPasswordExpiresAt}` · รหัสชั่วคราวใหม่อายุ **24 ชม.** · รหัสเดิม (ชั่วคราวหรือที่ owner ตั้งเอง) ใช้ไม่ได้**ทันที** ใน `UPDATE` เดียวกัน · ตั้ง `password_changed_at = now()` → refresh token ที่ออกก่อนหน้านั้นใช้ไม่ได้ (ADR-0009 addendum 2026-09-26) · audit `platform.owner.temp_password_issued` มี `platform_admin_id` ไม่มีรหัส · `{id}` ไม่ใช่ UUID → `400 INVALID_TENANT_ID` · ไม่พบร้าน → `404` · ร้านไม่มี owner ที่ active → `404 OWNER_NOT_FOUND` |
| GET | `/platform/tenants/{id}/audit?before=&limit=` | platform admin | – | **#443 (2026-10-03):** `audit_log` ของร้านเดียว (ทั้งแถวของ platform admin และของคน/เครื่องในร้าน) เรียงใหม่→เก่า keyset บน `(created_at, id)` → `200 {items:[{id, action, entity, entityId, actor, device, ip, createdAt}], nextCursor}` · `actor` = `{type:'platform_admin', id, username}` / `{type:'user', id, username}` / `{type:'device', id, label, deviceNo}` / `{type:'system'}` (admin ก่อน → user → device) · `device` = เครื่องที่ใช้ เมื่อ actor เป็น user/admin (ไม่งั้น `null`) · `createdAt` เป็น ISO UTC **ไมโครวินาที** · `nextCursor` เป็นสตริงทึบ (base64url) ส่งกลับมาเป็น `before` ของหน้าถัดไป, `null` = หมดแล้ว · 🔴 **ไม่คืน `before`/`after` เลย** — JSONB สองช่องนั้นใส่อะไรก็ได้ตามคนเขียน ถ้าวันหนึ่งมีคนเขียนความลับลงไป allowlist จะรั่วเงียบ ๆ ตัดทิ้งทั้งหมดจึงเป็นทางเดียวที่รั่วไม่ได้ · `limit` ค่าเริ่ม 50, สูงสุด 200 (ตรวจรูปแบบก่อน แล้วค่อย clamp: `0`/ติดลบ/ไม่ใช่จำนวนเต็ม/ส่งซ้ำ → `400 INVALID_AUDIT_LIMIT`, `5000` → 200) · `before` ผิดรูป → `400 INVALID_AUDIT_CURSOR` (ก่อนแตะ Postgres) · `{id}` ไม่ใช่ UUID → `400 INVALID_TENANT_ID` · ไม่พบร้าน → `404` · **การอ่านเองก็ลง audit** (เจ้าของโปรเจกต์ตัดสิน): 1 แถว `platform.tenant.audit.read` ต่อคำขอ (`after: {limit, paged, returned}`) เขียน**หลัง** query จึงไม่โผล่ในหน้าที่ตัวเองอ่าน — best-effort เหมือน `GET /platform/tenants`/`GET /platform/tenants/{id}` (เขียน audit ไม่ได้ = log warn, คำขอยังสำเร็จ) · อ่านด้วย `ADMIN_DATA_SOURCE` (ข้าม RLS) จึงกรอง `tenant_id = $1` เองและ join ด้วย `(tenant_id, id)` เต็มคีย์ · index `idx_audit_tenant_time (tenant_id, created_at DESC)` เดิมพอ — EXPLAIN ANALYZE เป็น `postgres` (role ของ `ADMIN_DATA_SOURCE`) บน PG16 ร้านละ 200k แถว + ร้านอื่น 200k: Postgres แปลง `(created_at, id) < (…)` เป็น `Index Cond … created_at <= …` เอง หน้าลึก (offset 150k) อ่าน 6 buffers 0.09 ms จึงไม่เพิ่ม migration (2026-10-03) · CLI: `tenants:audit <id> [--limit] [--before]` · **404 ก็ลง audit (เจ้าของโปรเจกต์ตัดสิน 2026-10-03 — สัญญาณการสุ่มหา):** ร้านไม่พบ → 1 แถว `platform.tenant.audit.read_not_found` (`tenant_id` = `00000000-0000-0000-0000-000000000000`, `entity='tenants'`, `entity_id` = id ที่ขอ, `after: {outcome:'not_found'}`) เขียนบน `ADMIN_DATA_SOURCE` (autocommit) **ก่อน** throw จึง commit เอง · `400` (id/limit/cursor ผิดรูป) **ไม่ลง audit** · best-effort เหมือนกัน |
| GET | `/platform/system` | platform admin | – | **#443 (2026-10-03):** แผงระบบ → `200 {gitSha, ready, checks:{postgres, redisCache, redisQueue}, queues:[{name, counts:{waiting, prioritized, active, delayed, failed, completed} \| null}], backup:{offsite:'not_configured', message}, checkedAt}` · `gitSha` = commit ที่ image นี้ build มา (build-arg `GIT_SHA` จาก job `build-image` ใน `server.yml` — ดู `07_CICD_DEPLOY.md`) — build เองในเครื่อง/ไม่ใช่ hex = `null` ไม่เดา · `checks` คือ `HealthService.readiness()` ตัวเดียวกับ `/health/ready` (ไม่มีโค้ดตรวจซ้ำ) แต่ endpoint นี้ตอบ **200 เสมอ** แม้ `ready:false` — ไม่ใช่ readiness gate · `queues` ครบทุกคิวใน `ALL_QUEUES` รวม `dlq` — นับไม่ได้ภายใน 2 วิ (connection ของ BullMQ ไม่มี `commandTimeout`) → `counts: null` · `backup` เป็น**ข้อความคงที่** (เจ้าของโปรเจกต์ตัดสิน: ไม่ mount โฟลเดอร์ backup เข้า container) — offsite ยังไม่ได้ตั้ง (#363 parked) dump อยู่บน VM เท่านั้น; **ห้ามเขียนว่า backup พร้อม** · ลง audit `platform.system.read` (`tenant_id` = UUID ศูนย์ แบบ `GET /platform/tenants`) best-effort · CLI: `system` |

> 🔴 **ทุก endpoint ในตารางนี้ต้องเขียน `audit_log` ทุกครั้งที่ถูกเรียก** (ใคร, endpoint ไหน, แตะ tenant ใด) — ADR-0002 กติกาข้อ 3

### 4.2 Tenant plane (ตารางเดียวจบ)

Base path `/api/v1` (§1.1) — JWT ที่ใช้ต้องได้ `aud: "tenant"` มี `tid`

> คอลัมน์ **Device role** อ้างตามตารางความสามารถใน ADR-0004 (เส้นแบ่งคือ "แตะลิ้นชักเก็บเงินไหม"
> ไม่ใช่ "แตะสต็อกไหม"): `pos เท่านั้น` = เครื่องขาย 1 เครื่องต่อร้าน (ขาย/คืน/รับชำระเครดิตช่าง/
> เปิด-ปิดกะ+`drawer_entries`/พักบิล/ออกเลขใบเสร็จ — เขียน offline ได้เฉพาะเครื่องนี้), `ทั้งคู่` =
> `pos` + `backoffice` เรียกได้ทั้งคู่ (`backoffice` ต้องออนไลน์เสมอ เขียนตอนออฟไลน์ไม่ได้ — เฟส 2),
> `–` = ไม่มีแนวคิดเครื่อง (auth/health/metrics) **ADR-0004 เองระบุว่า "รายการ endpoint ที่จำกัดเฉพาะ
> `pos` รอยืนยัน"** — แถวที่ไม่ตรงกับหมวดในตารางความสามารถของ ADR ตรง ๆ (เช่น `/sales/:id/void`,
> `/shifts/*`, `/sync/*`) ใช้หลักการเดียวกัน **"อะไรก็ตามที่เกี่ยวกับบิล ทำที่เครื่องขาย"** เป็นการตีความ
> ของเอกสารนี้ ควรให้เจ้าของโปรเจกต์ยืนยันอีกรอบก่อน implement
> *(2026-09-23: ADR-0004 "ยังไม่เคาะ" บันทึกว่าเคาะแล้ว 2026-09-04 — "เอาตามตารางเดิม" · "อะไรก็ตามที่เกี่ยวกับบิล ทำที่เครื่องขาย")*
>
> 🔄 **คอลัมน์ Auth — แก้ 2026-09-23 ตาม E1 (ADR-0004/0009 addendum รอบ 2, 08 §3):** role คนเหลือ `owner` ค่าเดียว
> (migration `1788652803001-SingleOwnerRole`) และไม่มี guard ตรวจ role คนเหลืออยู่ใน `server/src` — ช่องที่เคยเขียน
> ~~`manager`~~ จึงหมายถึง **"ล็อกอินแล้ว" (✔)** เท่ากับแถวอื่น · ที่ยังเข้มกว่า ✔ มีแค่ "ต้องมี `did`" (F6 + route ที่ออกเลขเอกสาร)

| Method | Path | Auth | Device role | Cache | Queue | Idempotent |
|---|---|---|---|---|---|---|
| POST | `/auth/token` `{username, password, deviceToken?}` | – | – (server resolve `did`/`drole` จาก `deviceToken`) | – | – | – *(#443 PR3: รหัสชั่วคราว → `200 {passwordChangeRequired: true, passwordChangeToken, user}` **ไม่มี** `accessToken`/`refreshToken` · รหัสชั่วคราวหมดอายุ → `401 TEMP_PASSWORD_EXPIRED` · login ปกติคืน `passwordChangedAt` เพิ่ม)* |
| POST | `/auth/change-password` `{newPassword}` 🆕 | `pwchange` เท่านั้น | – | – | – | – *(#443 PR3: token `typ:'pwchange'` อายุ 10 นาที ที่ได้จาก login ด้วยรหัสชั่วคราว — route อื่นทุกตัวปฏิเสธ token นี้ (ต้องการ `typ:'access'`) · `newPassword` NFC → 12..128 → รายการรหัสยอดฮิต/ชื่อร้าน → ≠ รหัสชั่วคราว ไม่ผ่าน = `400 WEAK_PASSWORD` + `details.reason` (`required`/`too_short`/`too_long`/`common`/`same_as_temp`) ก่อน argon2 hash และก่อนทรานแซกชัน · สำเร็จ = `200 {accessToken, refreshToken, user}` · ใช้ token ซ้ำ/หลังรีเซ็ต/รหัสชั่วคราวหมดอายุ = `401`)* |
| POST | `/auth/refresh` | refresh | – (เช็ค `devices.retired_at` ของ `did`) | – | – | – |
| POST | `/auth/device` `{code}` 🆕 *(2026-10-22: `429 RATE_LIMITED` เกิน 10 ครั้ง/IP/60 วิ หรือผิดรวมทุก IP 100 ครั้ง/600 วิ — นับก่อนแตะ DB เหมือน `/auth/token`)* | – | – | – | – | – |
| GET | `/auth/me` | ✔ | ทั้งคู่ | – | – | – |
| GET | `/devices` 🆕 | ~~owner~~ **ต้องมี `did`** (2026-09-15 F6, 08 §3) | ทั้งคู่ | – | – | – |
| POST | `/devices` `{label, role}` 🆕 | ~~owner~~ **ต้องมี `did`** (2026-09-15 F6, 08 §3) | ทั้งคู่ | – | – | ✔ |
| POST | `/devices/{id}/retire` `{physicalCash?}` 🆕 (#144) · *(2026-09-23, F7: body รับ `{force?, note?}` ด้วย — `force: true` ต้องมี `note` ไม่งั้น 400 · op ค้างและไม่ force = `409 DEVICE_HAS_UNSYNCED_OPS`, `devices.controller.ts:104-114`)* | ~~owner~~ **ต้องมี `did`** (2026-09-15 F6, 08 §3) | ทั้งคู่ | – | – | ✔ |
| **GET** | **`/bootstrap`** 🆕 (#25) | ✔ | ทั้งคู่ | `ETag`/`304`, ไม่ใช่ Redis — ดู §3.1 (#32 ไม่ทำ Redis cache ให้ bootstrap — ไม่มีใน §5) | – | – |
| GET | `/products` (`?search=` / `?partNo=` / `?updatedSince=`) *(+ `&afterId=` keyset, `?category=`)* | ✔ | ทั้งคู่ | ✅ 5m *(ยกเว้น `?updatedSince=` — ไม่ cache, 2026-12-28)* | – | – |
| GET | `/products/:id` | ✔ | ทั้งคู่ | ✅ 5m | – | – |
| POST | `/products` | ~~manager~~ ✔ | ทั้งคู่ | invalidate | – | ✔ |
| PATCH | `/products/:id` | ~~manager~~ ✔ | ทั้งคู่ | invalidate | – | ✔ |
| DELETE | `/products/:id` | ~~manager~~ ✔ | ทั้งคู่ | invalidate | – | ✔ |
| POST | `/products/:id/adjust-stock` | ~~manager~~ ✔ | ทั้งคู่ | invalidate | – | ✔ |
| PUT | `/products/:id/image` 🆕 *(2026-10-10, §3.2 — body รูปดิบ ≤ 3 MB, sharp ทำก่อน claim)* | **owner เท่านั้น** (`403 OWNER_ONLY`) | ทั้งคู่ | invalidate | – | ✔ (fingerprint = sha256 ของไบต์รูป) |
| DELETE | `/products/:id/image` 🆕 *(2026-10-10)* | **owner เท่านั้น** | ทั้งคู่ | invalidate | – | ✔ |
| GET | `/ai/status` 🆕 *(2026-12-25, §3.2.1)* | ✔ | ทั้งคู่ | – | – | – |
| POST | `/ai/product-suggestions` 🆕 *(2026-12-25, §3.2.1 — body รูปดิบ ≤ 3 MB หรือ JSON 1–4 รูป ≤ 8 MB, 30 ครั้ง/นาที/ร้าน)* | ✔ + **ต้องมี `did`** | ทั้งคู่ | – | – | – *(ไม่เขียนข้อมูล)* |
| GET | `/categories` (คืน `[{name,color}]`) | ✔ | ทั้งคู่ | ✅ 3600s ±10% (#32) | – | – |
| POST/DELETE | `/categories` | ~~manager~~ ✔ | ทั้งคู่ | invalidate | – | ✔ |
| GET | `/products/:id/suppliers` | ✔ | ทั้งคู่ | – | – | – |
| GET | `/suppliers` (ทุกแถวของสินค้าที่ยังไม่ถูกลบ, 2026-10-08) | ✔ | ทั้งคู่ | – | – | – |
| POST/PATCH/DELETE | `/suppliers/:id?` | ~~manager~~ ✔ | ทั้งคู่ | – | – | ✔ |
| GET | `/movements` | ✔ | ทั้งคู่ | – | – | – |
| GET | `/customers` | ✔ | ทั้งคู่ | ✅ 1m ±10% (#32 — เฉพาะ list; ล้างเมื่อ customers CRUD / ขาย / void / คืน ที่ระบุลูกค้า / import) | – | – |
| POST/PATCH/DELETE | `/customers/:id?` | ✔ | ทั้งคู่ | invalidate | – | ✔ |
| GET | `/customers/:id` *(เพิ่ม 2026-09-23 — มีในโค้ดแต่ตกหล่น)* | ✔ | ทั้งคู่ | – | – | – |
| GET | `/customers/:id/sales` | ✔ | ทั้งคู่ | – | – | – |
| GET | `/mechanics` | ✔ | ทั้งคู่ | ✅ 1m ±10% (#32 — เฉพาะ list; ล้างเมื่อ mechanics CRUD / ขาย / void / คืน ที่ระบุช่าง / credit-payments / import) | – | – |
| POST/PATCH/DELETE | `/mechanics/:id?` | ~~manager~~ ✔ | ทั้งคู่ | invalidate | – | ✔ |
| GET | `/mechanics/:id` · `/mechanics/:id/sales` *(เพิ่ม 2026-09-23 — มีในโค้ดแต่ตกหล่น)* | ✔ | ทั้งคู่ | – | – | – |
| POST | `/mechanics/:id/credit-payments` | ✔ | **pos เท่านั้น** | invalidate | – | **✔ บังคับ** |
| **POST** | **`/sales`** | ✔ | **pos เท่านั้น** | invalidate | ✅ post-process | **✔ บังคับ** |
| GET | `/sales` | ✔ | ทั้งคู่ | – | – | – |
| GET | `/sales/:id` · `/sales/:id/refunded-qty` | ✔ | ทั้งคู่ | – | – | – |
| PUT | `/sales/:saleId/photos/:photoId?takenAt=&sortOrder=` 🆕 *(2026-10-12, รูปหลักฐานตอนขาย — สัญญาเต็มที่ `10_SALE_PHOTO_EVIDENCE.md §4.3`: body รูปดิบ ≤ 3 MB, sharp ทำก่อน claim, ล็อก `sales` `FOR UPDATE` ก่อน, ≤ 5 รูป/บิล = `409 SALE_PHOTO_LIMIT`, photoId replay ถาวรตาม sha256 ของ body, ตอบ `200` เสมอ)* | ✔ (role ใดก็ได้) | **pos เท่านั้น** (`403 DEVICE_ROLE_FORBIDDEN` ก่อนตรวจ body) | – | – | ✔ (fingerprint = path จริง + sha256 ของไบต์รูป) |
| GET | `/sales/:saleId/photos` · `/sales/:saleId/photos/:photoId/:variant` (`t`\|`p`, ไบต์ `image/webp` ล้วน) 🆕 *(2026-10-12, `10 §4.4/§4.5`)* | ✔ | ทั้งคู่ | – (`Cache-Control: no-store`) | – | – |
| POST | `/sales/:id/settle` 🆕 *(2026-12-26, รายละเอียดใต้ `POST /sales` §3.1)* — ไม่มี body · `Idempotency-Key` = **key เดิมของบิลที่คำตอบหาย** · ตอบ `200` `{ recorded: true, sale }` หรือ `{ recorded: false }` | ✔ | **pos เท่านั้น** | – | – | ✔ (key เดิมของบิล) |
| POST | `/sales/:id/void` 🆕 | ~~manager+PIN *(รวม `owner` — #23 ตีความว่าเจ้าของร้านไม่ได้ต่ำกว่า manager `users.role` เป็น flat list ไม่ได้บอกลำดับ ถ้าไม่ใช่แบบนี้ต้องแก้ที่นี่)*~~ 🔄 **แก้ 2026-09-23 ตาม E3 (ADR-0009 addendum รอบ 2, 08 §3/§12): ✔ + body `{ reason }` บังคับ ไม่มี PIN** — ไม่มีเหตุผล/ว่าง = `400` (`sales.controller.ts:136-146`) · ตอบ `200` · 🔴 **#94 (ข้อตัดสินเจ้าของร้าน 2026-09-13): void ได้เฉพาะบิลที่ `shift_id` ตรงกับกะที่เปิดอยู่ของเครื่องที่เรียก** — ไม่มีกะเปิด = `409 NO_OPEN_SHIFT` · บิลของกะอื่น (ปิดแล้ว, ของเครื่องอื่น, หรือ `shift_id` null จากบิลนำเข้า) = `409 SALE_NOT_IN_OPEN_SHIFT` → ให้ออกใบลดหนี้ (`POST /returns`) แทน ซึ่งลงกะปัจจุบัน · ตรวจหลัง `SALE_VOIDED`/`SALE_HAS_RETURNS` และอ่านลิ้นชัก `FOR SHARE` (ปิดกะรอ void ที่กำลังทำ) · replay ด้วย `Idempotency-Key` เดิมหลังปิดกะยังได้ผลเดิม | **pos เท่านั้น** | invalidate | – | ✔ |
| **POST** | **`/returns`** · 🔴 #100: `refundMethod = 'เงินสด'` ไม่มีกะเปิด = `409 NO_OPEN_SHIFT` (วิธีอื่นรับได้ `shift_id` null) | ✔ | **pos เท่านั้น** | invalidate | ✅ post-process | **✔ บังคับ** |
| GET | `/returns` | ✔ | ทั้งคู่ | – | – | – |
| GET | `/purchase-orders` · `/purchase-orders/:id` *(ตัวหลังเพิ่ม 2026-09-23)* | ✔ | ทั้งคู่ | – | – | – |
| POST | `/purchase-orders` | ~~manager~~ **ต้องมี `did`** (เลข PO ของเครื่อง, 2026-09-23) | ทั้งคู่ | – | – | ✔ |
| **POST** | **`/purchase-orders/:id/receive`** | ~~manager~~ ✔ | ทั้งคู่ | invalidate | – *(2026-09-23: ไม่ enqueue งานใด — ดู §6)* | **✔ บังคับ** |
| POST | `/purchase-orders/:id/cancel` · DELETE | ~~manager~~ ✔ | ทั้งคู่ | – | – | ✔ |
| GET/POST/PATCH/DELETE | `/quotes/:id?` | ✔ · *(2026-09-23: `POST` ต้องมี `did` — เลข QT ของเครื่อง)* | ทั้งคู่ | – | – | ✔ |
| POST | `/quotes/:id/duplicate` | ✔ · *(2026-09-23: ต้องมี `did`)* | ทั้งคู่ | – | – | ✔ |
| POST | `/quotes/:id/convert` | ✔ | **pos เท่านั้น** | invalidate | ✅ | **✔ บังคับ** |
| POST | `/quotes/purge` | ~~manager~~ ✔ | ทั้งคู่ | – | ✅ 202 | ✔ |
| GET | `/parked-sales` · POST · DELETE | ✔ | **pos เท่านั้น** | – | – | ✔ |
| GET | `/shifts/current` · `/shifts/history` | ✔ | ทั้งคู่ | – | – | – |
| POST | `/shifts/open` · `/close` · `/current/entries` | ✔ | **pos เท่านั้น** | – | – | ✔ |
| GET | `/reports/*` | ✔ | ทั้งคู่ | – *(ยังไม่ cache — §5 บอก "ปล่อยหมดอายุเอง" ขัดกับ AC3 ของ #32 ที่ให้อ่านหลังเขียนต้องสด → คำถามถึงเจ้าของโปรเจกต์ ดู `server/README.md` The server cache)* | – | – |
| GET | `/settings` | ✔ (ทุก role) | ทั้งคู่ | ✅ 3600s ±10% (#32) | – | – |
| PATCH | `/settings` | ~~manager~~ ✔ | ทั้งคู่ | invalidate (#32) | – | ✔ |
| GET | `/payment-accounts` 🆕 *(2026-10-10, §3.10)* | ✔ (ทุก role) | ทั้งคู่ | – | – | – |
| POST · PATCH `/:id` · DELETE `/:id` | `/payment-accounts` 🆕 *(2026-10-10, §3.10 — body ≤ 1 MB เฉพาะ owner)* | **`owner` เท่านั้น** (ไม่ต้องมี `did`) | ทั้งคู่ | – | – | ✔ |
| POST | `/backup/export` | ~~**owner เท่านั้น**~~ **ต้องมี `did`** (2026-09-15 F6) | ทั้งคู่ | – | ✅ ~~`tenant-export`~~ คิว `backup` job `tenant.export` *(2026-09-23 ตาม `queue.constants.ts`)* | ~~✔~~ *(2026-09-23: ไม่ผ่าน `runIdempotent` — ยิงซ้ำ = job ใหม่, `backup.controller.ts:46-78`)* |
| GET | `/backup/jobs/:id` *(เพิ่ม 2026-09-23 — อยู่ §3.10 แต่ตกจากตารางนี้)* | **ต้องมี `did`** | ทั้งคู่ | – | – | – |
| GET | `/backup/jobs/:id/download` 🆕 *(2026-09-25)* | **ต้องมี `did`** | ทั้งคู่ | – | – | – |
| GET | `/review-items?status=` 🆕 *(เพิ่ม 2026-09-23 — 08 §14, หน้า "รอ owner")* | ✔ | ทั้งคู่ | – | – | – |
| POST | `/review-items/:id/reviewed` 🆕 *(เพิ่ม 2026-09-23 — ตอบ `200`, ไม่แตะเงิน/สต็อก)* | ✔ | ทั้งคู่ | – | – | ✔ |
| ~~POST~~ | ~~`/backup/import`~~ → ย้ายไป **§4.1 admin plane** | – | – | – | – | – |
| POST | `/backup/import` 🆕 *(2026-10-07 — §3.10, `?mode=replace&confirmShopName=` แทนที่ทั้งร้าน, ตอบ `202`)* | **`owner` + ต้องมี `did`** | ทั้งคู่ | – | ✅ คิว `tenant-import` job `tenant.import` | – *(ไม่ผ่าน `runIdempotent` เหมือน §4.1: pre-flight/insert อยู่บน `ADMIN_DATA_SOURCE` claim จะเปิด connection ที่สอง — ส่งซ้ำ = `409`; client ตั้ง `jobId` เองแล้วตามงานแทนการส่งซ้ำ)* |
| GET | `/backup/import/:jobId` 🆕 *(2026-10-07)* | **`owner` + ต้องมี `did`** | ทั้งคู่ | – | – | – |
| **GET** | **`/doc-counters`** 🆕 | ✔ | **pos เท่านั้น** | – | – | – |
| GET | `/export/:entity.csv` | ~~manager~~ ✔ *(2026-09-23: ยังไม่มีใน server)* | ทั้งคู่ | – | – | – |
| ~~POST~~ | ~~`/sync/push` · GET `/sync/pull` · `/sync/bootstrap`~~ | ~~✔~~ | ~~**pos เท่านั้น**~~ | – | – | ~~**✔ บังคับ**~~ |
| POST | `/sync/push` (2026-09-15, 08 §8 — `/sync/pull`/`/sync/bootstrap` ไม่ทำ) | **device token** (`X-Device-Token`) ไม่ใช่ JWT | **pos เท่านั้น** | – | – | **✔ บังคับ ต่อ op** |
| POST | `/sync/discards` 🆕 *(เพิ่ม 2026-09-23 — 08 §14 C15, ตอบ `200 {serverHasRow}`)* | JWT **หรือ** `X-Device-Token` (`TenantOrDeviceTokenGuard`) | ทั้งคู่ | – | – | ✔ |
| GET | `/health/live` · `/health/ready` *(2026-09-23: อยู่นอก `/api/v1` — §1.1)* | – | – | – | – | – |
| GET | `/metrics` *(2026-09-23: อยู่นอก `/api/v1`, Nginx ตอบ 404 จากข้างนอก)* | internal | – | – | – | – |

**`POST /backup/export`** (ADR-0005) — เจ้าของร้าน (`role='owner'`) เท่านั้น *(🔄 2026-09-23: ตาม F6 เงื่อนไขจริงคือ **ต้องมี `did`** — role คนมีแค่ `owner` อยู่แล้ว)*

> 📌 **ยุบ endpoint ซ้ำ (2026-09-04):** ADR-0005 เคยเสนอ `POST /tenant/export` เป็นของใหม่
> แต่ `POST /backup/export` เดิม**ทำสิ่งเดียวกันเป๊ะ** (202 + BullMQ + signed URL + โครง `sa_*`)
> จึงไม่สร้างตัวใหม่ — ใช้ของเดิมแล้วรัดสเปคให้แน่นตาม ADR-0005 แทน

* เป็น **BullMQ job แบบ async** (job `tenant-export` ดู §6) — export ทั้งร้านใหญ่เกินกว่าจะทำใน request เดียว
* คืนไฟล์โครง `sa_*` + `__meta` เดิมของ `DB.exportSnapshot()` — เปิดในแอปเดิมได้จริง
* ให้ **ลิงก์ดาวน์โหลดที่หมดอายุ** (ไม่ใช่ไฟล์ค้างตลอดไป)
  *(2026-09-25: ทำจริงแล้ว — worker เขียนไฟล์ลง volume `exports` (`EXPORT_DIR`, api ทั้ง 3 ตัว + worker mount ร่วมกัน)
  job ใน BullMQ เก็บแค่ descriptor ห้ามเก็บ snapshot ใน `returnvalue` อีก: `redis-queue` มีแค่ 192 MB + `noeviction`
  ร้านใหญ่ไม่กี่ครั้งก็เต็ม แล้วทุก BullMQ write ของทุกร้านล้มหมด · ไฟล์อายุ 1 ชม. เท่า `removeOnComplete` ของ job
  (`EXPORT_TTL_MS` = อายุ job + 15 นาที) — worker ลบไฟล์หมดอายุทุกครั้งที่ export และทุกชั่วโมงกับ `idem.cleanup` · ดาวน์โหลดผ่าน `GET /backup/jobs/:id/download`)*
* **เขียน `audit_log` ทุกครั้ง** — ไฟล์นี้มีชื่อ/เบอร์โทรลูกค้าทั้งร้าน (PDPA)
* **จำกัดความถี่** (เช่น วันละครั้ง) — เป็น endpoint ที่หนักที่สุดในระบบ
* 🔴 **ไม่มี restore รายร้าน** — endpoint นี้ export ได้อย่างเดียว **import กลับมาทับข้อมูลร้านตัวเองไม่ได้**
  (ADR-0005 รับปากแค่ "ขอไฟล์ข้อมูลร้านตัวเอง" ไม่รับปาก "ย้อนข้อมูล/กู้ของที่ลบผิด")
  *(2026-10-07: เจ้าของโปรเจกต์ตัดสินให้เจ้าของร้านแทนที่ข้อมูลทั้งร้านจากไฟล์ได้ — `POST /backup/import?mode=replace` ดู §3.10 · server เก็บสำเนาข้อมูลเดิมก่อนลบ)*

**Device enrolment** (ADR-0004 "การผูกเครื่อง" — เพิ่ม 2026-09-04)

> 🔄 *(2026-09-23)* ทุกคำว่า "`owner` เท่านั้น" ในรายการข้างล่าง **ถูกแทนด้วย F6** (ADR-0004 addendum รอบ 3): ต้องมี **`did`**
> (ล็อกอินพร้อม device token ที่ enrol แล้ว `pos` หรือ `backoffice`) · ไม่มี = `403 DEVICE_ROLE_FORBIDDEN` (`devices.controller.ts` `requireEnrolledDevice`)
> · retire รับ `{force, note}` เพิ่ม (F7 — ดูแถวในตาราง §4.2)

* `POST /devices` `{label, role}` — `owner` เท่านั้น · server กำหนด `device_no` ถัดไปที่ไม่เคยใช้
  (ห้ามใช้ซ้ำแม้เครื่องเดิม retire แล้ว) · คืน **enrolment code ใช้ครั้งเดียว** อายุสั้น · ถ้า `role='pos'`
  และร้านมี `pos` ที่ยังไม่ retire อยู่แล้ว → `409` (index `one_pos_per_tenant`) · เขียน `audit_log`
* `POST /auth/device` `{code}` — browser ของเครื่องนั้นแลก code เป็น **device token** (opaque, ยาว,
  server เก็บ `devices.token_hash`) · code ใช้ได้ครั้งเดียว · token เก็บใน localStorage/IndexedDB
  ล้างแล้ว = ต้อง enrol ใหม่ (ได้ `device_no` ใหม่ ชุดเลขเอกสารไม่ชนกับของเก่า)
* `POST /auth/token` รับ `deviceToken` (optional) → server resolve เป็น `did`/`drole` ใส่ JWT
  **ไม่มี `deviceId` ใน body ไม่ว่ากรณีใด**
* `POST /devices/{id}/retire` — `owner` เท่านั้น · **ปิดกะที่ค้างของเครื่องนั้นก่อน** (รับ `physicalCash`
  ใน body) แล้วตั้ง `retired_at` ใน transaction เดียว · `audit_log` · นี่คือปุ่ม "ย้ายเครื่องขาย"
* `GET /devices` — owner ดูรายการเครื่อง + สถานะ retire

> **ลงมือแล้ว #144 (2026-09-14)** — `server/src/devices/` · รายละเอียดใน `server/README.md` *Devices*
> * `POST /devices` → `201 {device, enrolCode}` · `device = {id, label, deviceNo, role, retiredAt, enrolled,
>   enrolExpiresAt, lastSeenAt}` (ไม่มี hash ใด ๆ) · `id` และ `deviceNo` จาก server เท่านั้น — ส่งมาใน body
>   ก็ไม่สนใจ · `deviceNo = max+1` ของทุกแถวรวมที่ retire แล้ว (ล็อก advisory ต่อร้าน) · code 8 ตัว hex
>   อายุ **15 นาที** (เจ้าของโปรเจกต์เคาะ 2026-09-15, #163) · `pos` ซ้ำ = `409 POS_DEVICE_EXISTS`
>   (`details {deviceId}`) · เกิน 99 = `409 DEVICE_NO_EXHAUSTED` · audit `device.create` (ไม่เก็บ code)
> * `POST /devices/{id}/retire` → `200 {device, shift}` · lock order **devices (`FOR NO KEY UPDATE`) → shifts
>   (`FOR UPDATE`)** · มีกะเปิดแต่ไม่ส่ง `physicalCash` = `409 PHYSICAL_CASH_REQUIRED` (`details {shiftId}`)
>   ไม่เขียนอะไรเลย · กะที่ปิดแล้วแต่ยัง `is_active` ถูก archive ด้วย (เก็บเงินที่นับตอนปิดไว้) · ล้าง
>   enrolment code ที่ค้าง · ไม่มีเครื่อง/ของร้านอื่น = `404 DEVICE_NOT_FOUND` · retire ซ้ำ = `409
>   DEVICE_ALREADY_RETIRED` · audit `device.retire`
> * หลัง retire: `POST /auth/token` ด้วย device token เดิม = 401, `/auth/refresh` = 401 (ADR-0009),
>   ออกเลขเอกสาร = `403 DEVICE_ROLE_FORBIDDEN`, `POST /shifts/open` = `403 DEVICE_ROLE_FORBIDDEN` (#144 —
>   access token เดิมยังอยู่ได้ถึง 15 นาที เปิดกะใหม่บนเครื่องที่ retire แล้วจะได้กะค้างแบบเดิมอีก)

**`GET /doc-counters`** (ADR-0007) — คืน high-water mark ของ `(device_id, doc_type, period)` — **ผู้ใช้คือเฟส 2**

* เฟส 1 server ยังออกเลขทุกชนิดเอง endpoint นี้ไม่อยู่ใน critical path ของเฟส 1 (ADR-0007 แก้ 2026-09-04)
  แต่**ทำไว้ล่วงหน้าแล้วใน #188** พร้อม seed ฝั่ง client — ตัวที่ใช้ผลจริง (ห้ามออกเลขออฟไลน์ ฯลฯ) คือเฟส 2
* เฟส 2 เครื่อง `pos` เรียกตอน **เปิดแอป/ล็อกอิน** เพื่อ seed counter ในเครื่อง: `local = max(local, server)`
  และ**ห้ามออกเลขออฟไลน์ถ้า period ปัจจุบันยังไม่เคยได้ seed** (`OFFLINE_NOT_ALLOWED`)
  *(🔄 2026-09-23: แทนโดย E8/C16 (ADR-0007 addendum รอบ 2–3, 08 §9) — ห้ามเฉพาะเครื่องที่**ไม่เคย seed เลย**/เพิ่งอัปเกรด ·
  ขึ้นเดือนใหม่ออฟไลน์เริ่ม `0001` ได้ · `OFFLINE_NOT_ALLOWED` ถูกยกเลิกแล้ว (§8.1) ข้อความเตือนฝั่งเครื่องอยู่ที่ §8.1.1 "เครื่องยังไม่ Seed เลขเอกสาร")*
* กันกรณี counter ใน Drift เพี้ยนโดยที่ device token ยังอยู่ (เช่น restore Drift จากไฟล์เก่า) —
  ส่วนกรณี IndexedDB ถูกล้างทั้งก้อน device token หายไปด้วย จึงเป็นการ enrol เครื่องใหม่ ไม่ใช่ seed

> **ลงมือแล้ว #188 (2026-09-15)** — `server/src/documents/doc-counters.*` · client `DocCounterSeeder`
> * `200 {deviceId, deviceNo, period, counters: [{docType, period, lastNo}]}` · เครื่องมาจาก `did` ใน token เท่านั้น
>   (query ใด ๆ ไม่สนใจ) · `period` = เดือนปัจจุบันตาม timezone ร้าน (สูตรเดียวกับตัวออกเลข) ให้ client
>   บันทึกเป็น period ที่ seed แล้วโดยไม่ต้องเดาจากนาฬิกาเครื่อง · `counters` คืน**ทุก period** ของเครื่องนี้
>   (ไม่ใช่แค่เดือนปัจจุบัน — ข้ามเดือนระหว่างนาฬิกา server กับเครื่องต้องไม่ทำแถวที่ยังออกเลขอยู่หาย และมีไม่เกิน
>   5 แถว/เดือน) · token ไม่ใช่ `pos` / ไม่มีเครื่อง / เครื่องไม่อยู่ในร้านนี้ / เครื่อง retire แล้ว =
>   `403 DEVICE_ROLE_FORBIDDEN`
> * client (เฉพาะ `USE_API_WRITES`, เครื่อง `pos`): Drift schema v6 `doc_counters` + `doc_counter_seeds` ·
>   seed เมื่อ `AuthCubit` emit `Authenticated` (เปิดแอปที่ session ยังอยู่ และหลังล็อกอิน) · ไม่ await ·
>   ดึงหรือพาร์สไม่ผ่าน = ไม่แตะแถวในเครื่องเลย · ทั้งสองตาราง key ด้วย `deviceId` (`devices.id`) ไม่ใช่ `deviceNo`
>   เพราะ `device_no` ไม่ซ้ำแค่ในร้านเดียว — browser ที่ enrol ใหม่เข้าอีกร้านด้วยเลขเดิมต้องไม่ได้ counter/marker เก่า
> * 🔴 แถวใน `doc_counter_seeds` พิสูจน์แค่ว่า **มีการ seed เกิดขึ้นเมื่อ `seededAt`** — **ไม่ได้**แปลว่า counter
>   ในเครื่องเป็นปัจจุบัน: เฟส 1 server ยังออกเลขต่อหลัง seed ตอนเช้า และ client ไม่ขยับ counter จาก response
>   ของการเขียน → #189 ต้อง seed ใหม่หรือเทียบกับ server ก่อนเชื่อ marker

---

## 5. Cache strategy (Redis, cache-aside)

| Key | ข้อมูล | TTL | ล้างเมื่อ |
|---|---|---|---|
| `t:{tid}:{ns}:gen` | generation token ต่อ namespace (#32) | 3600s ± 300s | ถูก `SET` เป็น token ใหม่ = invalidate ทั้ง namespace |
| `t:{tid}:products:g:{token}:list:…` | หน้ารายการสินค้า | 300s **+ jitter ±60s** | ขาย / void / คืน / รับของ / แก้สินค้า / ปรับสต็อก / import |
| `t:{tid}:products:g:{token}:item:{id}` | สินค้ารายชิ้น | 300s + jitter | เหมือนบน |
| `t:{tid}:categories:g:{token}:list` | หมวดหมู่ | 3600s ± 360s | เพิ่ม/ลบหมวด / import |
| `t:{tid}:settings:g:{token}:row` | ตั้งค่าร้าน | 3600s ± 360s | `PATCH /settings` / import |
| `t:{tid}:customers:g:{token}:list:…` | รายชื่อลูกค้า | 60s ± 6s | ดูตาราง write path ใน `server/README.md` |
| `t:{tid}:mechanics:g:{token}:list:…` | รายชื่อช่าง | 60s ± 6s | เหมือนบน |
| `t:{tid}:reports:summary:{from}:{to}` | KPI | 300s | (ปล่อยหมดอายุเอง) *(ยังไม่ทำ — ขัดกับ AC3 ของ #32 รอเจ้าของโปรเจกต์ตัดสิน)* |
| `t:{tid}:idem:{key}` | ผลลัพธ์ idempotency (ชั้นเร็ว) | 24h | – |
| `t:{tid}:status` | สถานะร้าน (`active`/`suspended`/`closed`) | 300s + jitter (แก้ 2026-09-04 — เดิม "ไม่หมดอายุ" ขัดกฎด้านล่างเอง) | `PATCH /platform/tenants/{id}/status` ล้างทันที (ADR-0003) · **miss / Redis ล่ม → อ่าน `tenants` ด้วย PK เสมอ ห้าม fail-open** (ADR-0003 ข้อ 5) |
| `t:{tid}:rl:{route}:{window}` | ตัวนับ rate limit ต่อ tenant (ADR-0006) | 1 window (เช่น 60s) | หมดอายุเองตาม window |

**กฎที่ต้องทำตาม (จาก Backend04):**
* **ทุก key ต้องมี TTL + jitter** — ไม่งั้นเจอ *cache avalanche* (key หมดอายุพร้อมกันหมด → DB โดนถล่ม)
* กัน *cache stampede*: cache miss ให้ใช้ Redis lock (`SET key NX PX 5000`) ให้ request แรกเท่านั้นที่ไป query DB
  — **ที่ทำจริง (#124):** lock เฉพาะ `GET /products` (list) · `TenantGuard` กับ `GET /products/:id` ไม่ lock
  เพราะวัดแล้วเป็น index lookup 0.008 / 0.026 ms ถูกกว่า round trip ของ lock เอง · waiter รอสูงสุด 1 s แล้วอ่าน DB เอง
  (ถือ connection ของ request อยู่ตลอดที่รอ) · รายละเอียดใน `server/README.md` *Stampede lock (#124)*
* **key ต้องขึ้นต้นด้วย `t:{tid}:` เสมอ** — cache รั่วข้ามร้านคือบั๊กที่แย่ที่สุดที่จะเกิดได้ในระบบ multi-tenant
* invalidate ต้องทำ**หลัง `COMMIT`** เท่านั้น (ถ้าล้างก่อนแล้ว transaction rollback = cache ค้างข้อมูลเก่า)
* อย่าใช้ `KEYS` ใน production — ใช้ `SCAN` หรือเก็บ tag set (`SADD t:{tid}:tags:products <key>`)

> **ที่ทำจริง (#32, 2026-09-14) — แจ้งเจ้าของโปรเจกต์:** ไม่ใช้ tag set แต่ใช้ **generation token ต่อ tenant ต่อ namespace**
> (`products` / `settings` / `customers` / `mechanics`) — invalidate = `SET t:{tid}:{ns}:gen <token ใหม่>` ครั้งเดียว ไม่มี `KEYS` ไม่มี `SCAN`
> เหตุผลหลัก: `redis-cache` เป็น `allkeys-lru` ถ้า tag set ถูก evict key ที่มันจดไว้จะค้างและไม่มีใครหาเจอเพื่อลบ
> (generation ที่ถูก evict = token สุ่มใหม่ = invalidate ในตัว) และ reader อ่าน token **ก่อน** query จึงกัน read-populate race ได้ด้วย
> ไม่มี ADR ข้อไหนบังคับ tag set — ข้อความข้างบนแค่ยกเป็นทางเลือกแทน `KEYS` ตาราง write path → key อยู่ใน `server/README.md` *The server cache (#32)*

### 5.1 Rate limit ต่อ tenant (ADR-0006) — บังคับ 2 ชั้น คนละหน้าที่

| ชั้น | ที่ไหน | key | กันอะไร |
|---|---|---|---|
| นอก (หยาบ) | Nginx `limit_req_zone` | **IP** | flood จากภายนอก, request ที่ยังไม่ผ่าน auth |
| ใน (แม่น) | NestJS guard + Redis | **`tenant_id`** (จาก JWT) | ร้านเดียวกินทรัพยากรจนร้านอื่นช้า (noisy neighbor) |

* **ทำที่ Nginx อย่างเดียวไม่ได้** — Nginx ตัวฟรี**อ่าน JWT ไม่ได้** (`auth_jwt` เป็นฟีเจอร์ของ NGINX Plus)
  จึงไม่รู้ว่า request เป็นของ tenant ไหน และให้ client ส่ง `X-Tenant-Id` มาเองก็ทำไม่ได้ —
  **ผิดกติกาข้อ 1 ที่เอกสารตั้งไว้เอง** (`tenant_id` มาจาก JWT เท่านั้น ห้ามมาจาก request) และเปิดช่องปลอม header เพื่อกินโควตาร้านอื่น
* Redis ที่ใช้ต้องเป็น **`redis-cache`** (`allkeys-lru`) **ไม่ใช่ `redis-queue`** — ตัวนับหายได้ ไม่เสียหาย
* เกินโควตา → `429` + header `Retry-After`
* **ยกเว้น `/health/live` และ `/health/ready`** — ไม่งั้น LB จะเข้าใจว่า instance ตาย
* **Redis ล่ม → guard ต้อง fail-open (ปล่อยผ่าน) ไม่ใช่บล็อกทั้งระบบ** — POS หยุดขายไม่ได้
* 🔴 **ตอนทำ k6 load test (§9) ต้องปิดหรือขยาย limit ให้ tenant ที่ใช้ทดสอบ** (`tenants.plan = 'loadtest'`)
  ไม่งั้นตัวเลขที่วัดได้คือ rate limiter ของตัวเอง ไม่ใช่ตัวระบบ

---

## 6. BullMQ jobs

| Queue | Job | Trigger | ทำอะไร |
|---|---|---|---|
| `sale-post` | `sale.created` | หลังขายสำเร็จ | อัปเดต materialized report, LINE notify ยอดขาย, พิมพ์สำรอง (invalidate cache **ไม่ได้อยู่ที่นี่** — ทำใน request หลัง commit, #32) |
| `sale-post` | `return.created` | หลังคืนสำเร็จ | เหมือนบน |
| `inventory` | ~~`po.received`~~ **`inventory.check`** | ~~รับของ~~ | ~~คำนวณต้นทุนใหม่,~~ เตือนของใกล้หมด · 🔄 *(2026-09-23 ตามโค้ด: job จริงชื่อ `inventory.check` enqueue โดย worker ของ `sale-post` เมื่อสินค้าบนบิล/ใบลดหนี้ `stock <= min_stock` — `sale-post.processor.ts:36-70` · รับของ PO ไม่ enqueue อะไร ต้นทุนเฉลี่ยคิดใน request เอง)* |
| `maintenance` | `quotes.purge` | manual / cron | ลบใบเสนอราคาเก่า |
| `maintenance` | `idem.cleanup` | repeatable ทุกชั่วโมง | ลบ idempotency key > 24h |
| `backup` | `tenant.export` | `POST /backup/export` (ADR-0005) | export ข้อมูลร้านเดียว (ไม่ใช่ทั้ง cluster) เป็นโครง `sa_*` + `__meta` เดิม (🔄 2026-10-10: ห่อเป็น `.zip` = `data.json` + `images/<imageKey>.webp`), สร้างลิงก์ดาวน์โหลดที่หมดอายุ, เขียน `audit_log` — **ไม่ใช่ backup สำหรับ restore** |
| `tenant-import` | `tenant.import` | `POST /platform/tenants/{id}/import` (ADR-0005, #239) | นำเข้าข้อมูลตอน onboard ร้านใหม่เท่านั้น — ปฏิเสธถ้า tenant มีบิลอยู่แล้ว · **คิวแยกจาก `backup`** แม้เป็นงานฝั่งเดียวกัน (ADR-0005) เพราะ `@nestjs/bullmq` สร้าง Worker หนึ่งตัวต่อคิวต่อคลาส — สองคลาสแย่งคิวเดียวกันจะสุ่มว่าใครได้ job (เหตุผลเต็มใน `server/README.md` §*Tenant import*) · endpoint ตอบ `202` + `jobId`, เช็คสถานะที่ `GET /platform/tenants/{id}/import/{jobId}` |
| ~~`sync`~~ | ~~`sync.apply`~~ | ~~`/sync/push` (Arch C)~~ | ~~apply command จากเครื่องที่ออฟไลน์~~ — **ไม่ทำ (2026-09-15, 08 §8): push ตอบผลต่อ op ในคำขอเดียวกัน** |

**กติกา (จาก Backend05):**
* ทุก job ต้อง **idempotent** — BullMQ เป็น at-least-once, job รันซ้ำได้เสมอ
* `attempts: 3` + `backoff: exponential` + **dead-letter queue** สำหรับงานที่ล้มถาวร
* ใส่ `tenantId` + `correlationId` ใน job payload ทุกตัว (ไม่งั้น worker set `app.tenant_id` ไม่ได้ และไล่ log ไม่ได้)
* **ห้าม** ให้ worker เขียนงานที่ต้องตอบ user ทันที — การขายต้อง sync ตอบใน request (ต่างจาก Flash Sale assignment ที่โยนเข้า queue ได้ เพราะที่นี่พนักงานต้องได้ใบเสร็จเดี๋ยวนั้น)

---

## 7. Sync endpoints (ใช้เฉพาะ Architecture B / C)

> 🔴 **แทนที่ 2026-09-15** — สัญญาของ `POST /sync/push` ที่ใช้จริงอยู่ที่ [`08_PHASE2_SPEC.md §8`](08_PHASE2_SPEC.md)
> (ยืนยันด้วย device token, ผลต่อ op `applied`/`rejected`/`retry`, service เดียวกับ endpoint ออนไลน์) ·
> `GET /sync/pull?since=serverSeq` / `GET /sync/bootstrap` / `change_log` **ไม่ทำ** (#191 — pull ใช้ keyset `GET /products?updatedSince=&afterId=` + `meta.nextCursor`, 08 §15) ·
> job `sync.apply` ใน §6 ไม่ทำ — push ตอบผลในคำขอเดียวกัน · ตารางและตัวอย่างข้างล่างเก็บไว้เป็นประวัติ
> *(2026-09-23: ที่ server มีจริงใน `sync.controller.ts` = `POST /sync/push` (`X-Device-Token`, `200`) และ `POST /sync/discards` (08 §14) เท่านั้น ·
> body ของ push ไม่มี `deviceId` แล้ว — เครื่องมาจาก token)*

| Method + Path | ทำอะไร |
|---|---|
| `GET /sync/bootstrap` | ดึงข้อมูลทั้งร้านครั้งแรก (เครื่องใหม่) — ตอบเป็น stream/แบ่งหน้า + คืน `serverSeq` ปัจจุบัน |
| `GET /sync/pull?since={serverSeq}&limit=500` | ดึงการเปลี่ยนแปลงหลัง cursor นี้ จาก `change_log` |
| `POST /sync/push` | ส่ง batch ของ operation ที่ค้างในเครื่อง (outbox) — **ต้องมี `Idempotency-Key` ต่อ operation** |

```jsonc
// POST /sync/push
{ "deviceId": "0198e300-aa01-7b2c-9d3e-4f5a6b7c8d90", "ops": [
    { "opId": "0198e3a2-0001-7c4d-8e5f-6a7b8c9d0e01", "type": "sale.create",  "payload": { /* SaleInput */ }, "clientTime": "2026-08-25T02:00:00Z" },
    { "opId": "0198e3a2-0002-7c4d-8e5f-6a7b8c9d0e02", "type": "stock.adjust", "payload": { /* … */ },        "clientTime": "2026-08-25T02:05:00Z" }
] }

// 200 — ตอบแยกผลทีละ op (บาง op สำเร็จ บาง op ไม่สำเร็จได้)
{ "status": "success",
  "data": { "results": [
      { "opId": "0198e3a2-0001-7c4d-8e5f-6a7b8c9d0e01", "status": "applied",  "serverId": "0198e3a2-7c10-7a3e-9b21-4f6d2c8e1a07" },
      { "opId": "0198e3a2-0002-7c4d-8e5f-6a7b8c9d0e02", "status": "rejected", "code": "INSUFFICIENT_STOCK",
        "message": "สต็อกไม่พอ:\nผ้าเบรกหน้า: สต็อก 0 แต่ต้องการ 1" }
  ], "serverSeq": 88421 } }
```

> **คำถามที่ต้องตอบให้ได้ก่อนเลือก B/C:** ถ้าเครื่อง A ขายของชิ้นสุดท้ายตอนออฟไลน์
> และเครื่อง B ก็ขายชิ้นเดียวกันตอนออนไลน์ — **ใครถูก?** และร้านจะจัดการยังไง?
> (ดู `03_ARCHITECTURE.md §4` และ `04_QA_SCRUTINY.md` Q3 — อันนี้เถียงกันหนักที่สุด)

---

## 8. Error codes

| HTTP | code | ข้อความไทย (ตรงตัวจาก `db.js`) |
|---|---|---|
| 409 | `INSUFFICIENT_STOCK` | `สต็อกไม่พอ:\n<name>: สต็อก <n> แต่ต้องการ <m>` |
| 409 | `OVER_REFUND` | `คืนเกินจำนวนที่ขาย:\n<name>: คืนได้อีก <n> แต่ขอคืน <m>` |
| 404 | `SALE_NOT_FOUND` | `Sale not found` |
| 404 | `SHIFT_NOT_FOUND` | – (ไม่แสดงให้ผู้ใช้เห็น · `GET /reports/closing?shiftId=` กับกะที่ไม่มี หรือเป็นของร้านอื่น — เพิ่มตอน #30) |
| 409 | `SALE_VOIDED` | `Bill already voided` |
| 409 | `DRAWER_CLOSED` | `ลิ้นชักปิดแล้ว ไม่สามารถบันทึกรายการเงินเพิ่มได้` |
| 400 | `INVALID_BACKUP` | `ไฟล์สำรองไม่ถูกต้อง — ไม่พบข้อมูล __meta` *(2026-09-23 ตรวจกับโค้ด: ข้อความนี้ออกจาก `POST /platform/tenants/{id}/import` ผ่าน `BadRequestException` ธรรมดา `code` ที่ได้จริงจึงเป็น `BAD_REQUEST` ไม่ใช่ `INVALID_BACKUP` — `tenant-import.service.ts:139`, `http-exception.filter.ts:37`)* |
| 409 | `NO_OPEN_SHIFT` | `No open shift` (ลิ้นชัก/ปิดกะ และตั้งแต่ 2026-09-13 `POST /sales` + `POST /mechanics/:id/credit-payments` ด้วย — ไม่มีกะเปิด = ไม่รับเงิน · #94: `POST /sales/:id/void` ด้วย · #100: `POST /returns` ที่คืนเป็น `'เงินสด'` ด้วย) |
| 409 | `IDEMPOTENCY_KEY_REUSED` | – (ไม่แสดงให้ผู้ใช้เห็น) |
| 400 | `IDEMPOTENCY_KEY_INVALID` | – (ไม่แสดงให้ผู้ใช้เห็น · header หาย หรือยาวเกิน 200 ตัวอักษร — เพิ่มตอน #18) |
| 503 | `IDEMPOTENCY_KEY_IN_FLIGHT` | `คำขอก่อนหน้ากำลังดำเนินการ กรุณารอสักครู่` (🔄 **เจ้าของโปรเจกต์ 2026-10-06:** แสดงให้ผู้ใช้เห็น ทุกเส้นทางเขียน — ขาย คืน กะ/ลิ้นชัก ตั้งค่า ลูกค้า รับชำระช่าง ฯลฯ · ใช้ข้อความที่มีในโค้ดอยู่แล้ว `server_error_resolver.dart` "เปลี่ยนได้ถ้าดีกว่า" · เดิม: ไม่แสดงให้ผู้ใช้เห็น · คำขอเดิมยังทำงานอยู่ ความพยายามยังจอดไว้ (id + key เดิม) กดซ้ำได้ ไม่เข้าคิว — เพิ่มตอน #18) |
| 503 | `IMAGE_BUSY` | `ระบบกำลังทำงานหนัก กรุณารอสักครู่` (รับรองโดยเจ้าของโปรเจกต์ 2026-10-23 — ข้อความเดียวกับ `RATE_LIMITED` · `PUT /products/:id/image` และ `PUT /sales/:saleId/photos/:photoId` เมื่อคิวถอดรูปของ process เต็ม (กำลังถอด 1 + รอ `IMAGE_SLOT_MAX_WAITING` = 4) — ตอบทันทีพร้อม header `Retry-After` · ไม่ใช่คำตัดสิน: ถอดรูปก่อน claim จึงยังไม่มีอะไรถูกเขียนหรือจอง key ความพยายามยังจอดไว้ (id + key เดิม) กดซ้ำได้ · import สำรองข้อมูลไม่โดนเพดานนี้ (รอคิวเสมอ) — review 2026-10-21) |
| 409 | `RECEIPT_NO_CONFLICT` | – (client ออกเลขใหม่เองก่อนพิมพ์ · ตอน sync เข้าคิว reconciliation — ADR-0007; เดิมโผล่แค่ใน §3.1) |
| 409 | `DOC_NUMBER_EXHAUSTED` | `เลขที่เอกสารของเครื่องนี้ครบ 9,999 ใบในเดือนนี้แล้ว ออกเอกสารต่อไม่ได้ กรุณาติดต่อทีมงาน` — **เจ้าของโปรเจกต์รับรอง 2026-10-07** (agent ร่าง) (เลขเอกสารของเครื่องนี้เต็มเดือน = 9,999 ใบ — เพิ่มตอน #19 ดู §8.1) |
| 409 | `SALE_HAS_RETURNS` | `บิลนี้มีการคืนสินค้าแล้ว ไม่สามารถยกเลิกได้` — **เจ้าของโปรเจกต์รับรอง 2026-10-07** (agent ร่าง) (บิลนี้มีใบลดหนี้แล้ว void ไม่ได้ — เพิ่มตอน #23 ดู §8.1) |
| 409 | `SALE_NOT_IN_OPEN_SHIFT` | `บิลนี้ไม่ได้อยู่ในกะที่เปิดอยู่ ยกเลิกบิลไม่ได้ กรุณาทำรายการคืนสินค้า (ใบลดหนี้) แทน` (เจ้าของโปรเจกต์ 2026-09-15, #145 · `This bill is not from the open shift and cannot be voided. Issue a credit note instead.` — void บิลที่ไม่ใช่ของกะที่เปิดอยู่ของเครื่องนี้ ให้ออกใบลดหนี้แทน — เพิ่มตอน #94 ดู §8.1) |
| 409 | `SALE_ID_REUSED` | `รหัสรายการซ้ำกับรายการอื่น กรุณาตรวจสอบ` — **เจ้าของโปรเจกต์รับรอง 2026-10-07** (agent ร่าง) (`id` ของบิลถูกใช้ไปแล้วกับบิลที่ยอดไม่ตรงกัน — เพิ่มตอน #20 ดู §8.1) |
| 409 | `CREDIT_LIMIT_EXCEEDED` | `เกินวงเงินเครดิต! ยอดค้างของช่างจะเกินวงเงิน กรุณาเลือกวิธีชำระอื่น` — **เจ้าของโปรเจกต์รับรอง 2026-10-07** (agent ร่าง) (ขายเครดิตเกินวงเงินโดยไม่มี `overrideCreditLimit: true` — client แสดง dialog เดิมแล้วส่งซ้ำ เพิ่มตอน #21 ดู §8.1 / §8.2) |
| 409 | `RETURN_PRICE_MISMATCH` | `ราคาคืนไม่ตรงกับราคาที่ขายจริง กรุณาค้นหาบิลแล้วทำรายการคืนใหม่อีกครั้ง` — **เจ้าของโปรเจกต์รับรอง 2026-10-07** (agent ร่าง) (บรรทัดใบลดหนี้ราคาไม่ตรงกับที่บิลแม่ขายจริง — เพิ่มตอน #22 ดู §8.1) |
| 409 | `REFUND_METHOD_NOT_ALLOWED` | `บิลนี้ไม่มีช่าง หักจากเครดิตไม่ได้ กรุณาเลือกคืนเป็นเงินสดหรือโอน` — **เจ้าของโปรเจกต์รับรอง 2026-10-07** (agent ร่าง) (เลือก `หักจากเครดิต` กับบิลที่ไม่มีช่าง — เพิ่มตอน #22 ดู §8.1) |
| 409 | `CREDIT_PAYMENT_EXCEEDS_BALANCE` | `จำนวนเงินเกินยอดค้างของช่าง กรุณาตรวจจำนวนเงินแล้วลองใหม่` — **เจ้าของโปรเจกต์รับรอง 2026-10-07** (agent ร่าง) (ช่างจ่ายเกินยอดค้างโดยไม่มี `allowOverpayment: true` — client แสดง dialog เดิมแล้วส่งซ้ำ เพิ่มตอน #24 ดู §8.1) |
| 409 | `CREDIT_PAYMENT_ID_REUSED` | `รหัสรายการซ้ำกับรายการอื่น กรุณาตรวจสอบ` — **เจ้าของโปรเจกต์รับรอง 2026-10-07** (agent ร่าง) (`id` ของการชำระถูกใช้ไปแล้วกับรายการที่ช่าง/ยอด/วิธีจ่ายไม่ตรงกัน — เพิ่มตอน #24 ดู §8.1) |
| 404 | `PO_NOT_FOUND` | – (`Purchase order not found` · receive/cancel กับ PO ที่ไม่มี หรือเป็นของร้านอื่น — เพิ่มตอน #26) |
| 409 | `PO_CANCELLED` | `ใบสั่งซื้อนี้ถูกยกเลิกแล้ว รับของไม่ได้ — ถ้าได้รับของจริง กรุณาสร้างใบสั่งซื้อใหม่` — **เจ้าของโปรเจกต์รับรอง 2026-10-07** (agent ร่าง) (`This purchase order is cancelled and cannot be received.` — รับของจาก PO ที่ยกเลิกแล้ว · หน้าจอเดิมซ่อนปุ่มรับของของ PO ที่ไม่ใช่ `open` จึงไม่มีเคสนี้ — เพิ่มตอน #26) |
| 404 | `QUOTE_NOT_FOUND` | `Quote not found` (– ไม่มีข้อความไทย · เพิ่มตอน #27) |
| 404 | `PARKED_SALE_NOT_FOUND` | `Parked sale not found` (– ไม่มีข้อความไทย · บิลพักถูกเรียกคืน/ลบไปแล้ว — เพิ่มตอน #27) |
| 409 | `QUOTE_ALREADY_CONVERTED` | `ใบเสนอราคานี้แปลงเป็นการขายแล้ว — ล้างตะกร้าแล้วเริ่มใหม่` — **เจ้าของรับรอง 2026-10-03 (#27, PR #574)** (ใบเสนอราคาแปลงเป็นบิลแล้ว — ขายซ้ำด้วยบิลอื่น หรือแก้ไขใบที่แปลงแล้ว — เพิ่มตอน #27 ดู §8.1) |
| 409 | `QUOTE_EXPIRED` | `ใบเสนอราคาหมดอายุแล้ว — ทำซ้ำ (ต่ออายุ) ก่อนขาย` — **เจ้าของรับรอง 2026-10-03 (#27, PR #574)** (ขายจากใบเสนอราคาที่หมดอายุ — เพิ่มตอน #27 ดู §8.1) |
| 409 | `QUOTE_CONVERTED_NOT_DELETABLE` | `ใบเสนอราคานี้แปลงเป็นการขายแล้ว ลบไม่ได้` — **เจ้าของรับรอง 2026-10-03 (#27, PR #574)** (`DELETE /quotes/:id` กับใบที่แปลงแล้ว — เจ้าของ 2026-10-03 #27 ข้อ 2 ดู §8.1) |
| 409 | `MECHANIC_HAS_BALANCE` | `ช่างยังมียอดค้างชำระ — รับชำระให้ครบก่อนลบ` — **เจ้าของรับรอง 2026-10-03 (PR #578)** (`DELETE /mechanics/:id` กับช่างที่ยังค้างชำระ — เจ้าของ 2026-10-03) |
| 409 | `DRAWER_INSUFFICIENT_CASH` | `เงินในลิ้นชักไม่พอ` — **เจ้าของรับรอง 2026-10-03 (PR #580)** (`POST /shifts/current/entries` `type='out'` เกินเงินที่ลิ้นชักควรมี — เจ้าของ 2026-10-03 ดู §8.1) |
| 404 | `DEVICE_NOT_FOUND` | – (`Device not found` · retire เครื่องที่ไม่มี หรือเป็นของร้านอื่น — เพิ่มตอน #144) |
| 409 | `POS_DEVICE_EXISTS` | `ร้านมีเครื่องขายอยู่แล้ว 1 เครื่อง กรุณาปลดเครื่องขายเดิมก่อนเพิ่มเครื่องใหม่` (#163 · `POST /devices` `role='pos'` ขณะร้านมี `pos` ที่ยังไม่ retire — เพิ่มตอน #144 ดู §8.1) |
| 409 | `DEVICE_NO_EXHAUSTED` | `เพิ่มเครื่องไม่ได้ ร้านใช้เลขเครื่องครบ 99 เครื่องแล้ว` (#163 · ร้านใช้ `device_no` ครบ 99 แล้ว — เพิ่มตอน #144 ดู §8.1) |
| 409 | `DEVICE_ALREADY_RETIRED` | `เครื่องนี้ถูกปลดไปแล้ว` (#163 · retire เครื่องที่ retire ไปแล้ว — เพิ่มตอน #144 ดู §8.1) |
| 409 | `PHYSICAL_CASH_REQUIRED` | `เครื่องนี้ยังมีกะเปิดอยู่ กรุณานับเงินในลิ้นชักและกรอกยอดก่อนปลดเครื่อง` (#163 · retire เครื่องที่มีกะเปิดอยู่โดยไม่ส่ง `physicalCash` — เพิ่มตอน #144 ดู §8.1) |
| 400 | `DOC_NUMBER_REQUIRED` | `จำเป็นต้องระบุเลขที่เอกสาร` (#268, เจ้าของโปรเจกต์ 2026-09-17) |
| 400 | `DOC_NUMBER_INVALID` | `รูปแบบเลขที่เอกสารไม่ถูกต้อง` (#268, เจ้าของโปรเจกต์ 2026-09-17) |
| 409 | `VOID_NEEDS_ONLINE` | `บิลออนไลน์สามารถยกเลิกได้เมื่อเชื่อมต่ออินเทอร์เน็ตเท่านั้น` (#268, เจ้าของโปรเจกต์ 2026-09-17) |
| 409 | `CLIENT_ID_REUSED` | `รหัสรายการซ้ำกับรายการอื่น กรุณาตรวจสอบ` (#268, เจ้าของโปรเจกต์ 2026-09-17) |
| 409 | `DEVICE_HAS_UNSYNCED_OPS` | `เครื่องนี้ยังมีรายการขายค้างส่ง กรุณาเชื่อมต่อเน็ตเพื่อส่งข้อมูลก่อนปลดเครื่อง` (#268, เจ้าของโปรเจกต์ 2026-09-17) |
| 400 | `WEAK_PASSWORD` | `รหัสผ่านไม่ผ่านเกณฑ์ ต้องมีอย่างน้อย 12 ตัวอักษร` (#364, เจ้าของโปรเจกต์ 2026-09-21) · 🔄 **#443 PR3:** ตอนนี้**ขึ้นที่หน้าร้านด้วย** (หน้าเปลี่ยนรหัสผ่าน) และมี `details.reason` — ข้อความตามเหตุผลดู §8.1 |
| 400 | `INVALID_TENANT_ID` | `รหัสร้านไม่ถูกต้อง` — เจ้าของโปรเจกต์รับรอง 2026-10-07 (#443 PR2) — ops เห็นเท่านั้น ไม่ขึ้นที่หน้าร้าน, `message` จริงเป็นอังกฤษ (`tenantId must be a lowercase UUID`) · UUID ตัวพิมพ์ใหญ่ก็ได้ code นี้ ไม่ normalise (เจ้าของโปรเจกต์เลือก 2026-10-06, #621) |
| 409 | `DEVICE_ALREADY_ENROLLED` | `เครื่องนี้ผูกกับบัญชีไปแล้ว หรือถูกปลดไปแล้ว ออกโค้ดใหม่ไม่ได้` — เจ้าของโปรเจกต์รับรอง 2026-10-07 (#443 PR2) — ops เห็นเท่านั้น ไม่ขึ้นที่หน้าร้าน, `message` จริงเป็นอังกฤษ |
| 401 | `TEMP_PASSWORD_EXPIRED` | `รหัสผ่านชั่วคราวหมดอายุแล้ว กรุณาติดต่อทีมงานเพื่อขอรหัสใหม่` — เจ้าของโปรเจกต์รับรอง 2026-10-07 (#443 PR3) — **ขึ้นที่หน้าร้าน** (หน้า login) |
| 401 | `DEVICE_RETIRED` · `DEVICE_TOKEN_INVALID` | ไม่แสดงตรง ๆ — client ลบ device token (+ PIN ออฟไลน์ที่ผูกกับเครื่องนั้น) แล้วขึ้นข้อความ §8.1.1 "device token ใช้ไม่ได้แล้ว" — เจ้าของโปรเจกต์รับรอง 2026-10-07 (#609, 2026-10-05) | `POST /auth/token` ที่แนบ `deviceToken` ของเครื่องที่ `retired_at` ไม่เป็น null / ที่ server ไม่รู้จัก — ปฏิเสธก่อนตรวจรหัสผ่าน (ข้อความ `message` อังกฤษเดิม `Device has been retired` / `Invalid device token`) · เดิมเป็น `UNAUTHORIZED` ไม่มี code จึงอ่านเหมือนรหัสผ่านผิดและ token เดิมค้างตลอด · `DeviceTokenGuard` (`/sync/push`) ยังเป็น `UNAUTHORIZED` เหมือนเดิม |
| 403 | `PASSWORD_CHANGE_REQUIRED` | `เจ้าของร้านต้องเปลี่ยนรหัสผ่านชั่วคราวก่อน จึงจะใช้งานเครื่องนี้ได้` — เจ้าของโปรเจกต์รับรอง 2026-10-07 (#443 PR3) |
| 400 | `OWNER_PASSWORD_NOT_ACCEPTED` | `ระบบไม่รับรหัสผ่านเจ้าของร้านจากผู้ดูแลแล้ว ระบบจะสุ่มรหัสชั่วคราวให้เอง` — เจ้าของโปรเจกต์รับรอง 2026-10-07 (#443 PR3) — ops เห็นเท่านั้น, `message` จริงเป็นอังกฤษ |
| 404 | `OWNER_NOT_FOUND` | `ร้านนี้ไม่มีบัญชีเจ้าของร้านที่ใช้งานอยู่` — เจ้าของโปรเจกต์รับรอง 2026-10-07 (#443 PR3) — ops เห็นเท่านั้น, `message` จริงเป็นอังกฤษ |
| 409 | `TENANT_CLOSED` | `ร้านนี้ปิดถาวรแล้ว เปลี่ยนสถานะไม่ได้อีก` — **เจ้าของโปรเจกต์รับรอง 2026-10-07** (#443 UX pass, 2026-10-03) — ops เห็นเท่านั้น (platform-ui + CLI), `message` จริงเป็นอังกฤษ · `PATCH /platform/tenants/:id/status` กับร้านที่ `closed` แล้ว — **`closed` เป็นสถานะสุดท้าย** (เจ้าของโปรเจกต์ตัดสิน 2026-10-03) ห้ามเปลี่ยนออก และ closed → closed ก็ปฏิเสธ |
| 400 | `INVALID_AUDIT_LIMIT` | `จำนวนรายการต่อหน้าไม่ถูกต้อง` — **เจ้าของโปรเจกต์รับรอง 2026-10-07** (#443, 2026-10-03) — ops เห็นเท่านั้น, `message` จริงเป็นอังกฤษ |
| 400 | `INVALID_AUDIT_CURSOR` | `ตำแหน่งหน้าถัดไปไม่ถูกต้อง กรุณาเริ่มจากหน้าแรกใหม่` — **เจ้าของโปรเจกต์รับรอง 2026-10-07** (#443, 2026-10-03) — ops เห็นเท่านั้น, `message` จริงเป็นอังกฤษ |
| 400 | `INVALID_ID` | `รหัสรายการไม่ถูกต้อง` — **เจ้าของโปรเจกต์รับรอง 2026-10-07** (#616, 2026-10-05) — `message` จริงเป็นอังกฤษ (`<field> must be a lowercase UUID`) ดู §8.1 |
| 401/403 | ~~`UNAUTHENTICATED`~~ **`UNAUTHORIZED`** / `FORBIDDEN` | – *(2026-09-23: 401 ที่ไม่ได้ตั้ง code ตกไปใช้ชื่อ `HttpStatus` = `UNAUTHORIZED` — `http-exception.filter.ts:37`)* |
| 404 | `CUSTOMER_NOT_FOUND` · `MECHANIC_NOT_FOUND` · `PRODUCT_NOT_FOUND` · `SUPPLIER_NOT_FOUND` | – *(เพิ่ม 2026-09-23 — มีในโค้ดแต่ตกหล่น · ไม่มีข้อความไทย)* |
| 403 | `PLATFORM_IP_FORBIDDEN` | – *(เพิ่ม 2026-09-23 — admin plane จาก IP นอก allowlist, #270 · `platform-auth.guard.ts:60`)* |
| 409 | `SHIFT_ALREADY_CLOSED` | `กะนี้ปิดไปแล้ว ปิดซ้ำไม่ได้ — ถ้าจะขายต่อ กรุณาเปิดกะใหม่` — **เจ้าของโปรเจกต์รับรอง 2026-10-07** (agent ร่าง) *(เพิ่มในตารางนี้ 2026-09-23 — อยู่ §8.1 แล้วแต่ตกจากตารางรวม)* |
| 429 | `RATE_LIMITED` | `ระบบกำลังทำงานหนัก กรุณารอสักครู่` | – |

> ⚠️ **พบ 2026-09-23 — ผล `rejected` ของ `POST /sync/push` ไม่ตรงกับตารางนี้ (รอเจ้าของโปรเจกต์ ไม่ได้แก้ข้อความในตาราง):**
> `sync.service.ts` `mapOpError` (บรรทัด ~826-930) เขียน `code`/`message` ของ op ใหม่เอง — `CREDIT_PAYMENT_EXCEEDS_BALANCE` → code
> **`OVERPAYMENT`** (ไม่มีในตารางนี้) · มี code **`UNKNOWN_OP_TYPE`** (ไม่มีในตารางนี้) · และข้อความไทยที่**ไม่เคยผ่านการเคาะ**:
> `สต็อกไม่พอ` (สั้นกว่าข้อความ `db.js` แถว `INSUFFICIENT_STOCK`), `ยอดชำระเกินยอดหนี้คงค้าง`, `ราคาคืนไม่ตรงกับราคาที่ขายจริง`,
> `เลขที่ใบเสร็จซ้ำ กรุณาทำรายการใหม่` — ขัดกติกา §1.2 / §8.1 ("ห้ามแต่งข้อความไทยเอง")
> **อัปเดต 2026-10-07:** `OVERPAYMENT` และ `RETURN_PRICE_MISMATCH` ของ `/sync/push` เปลี่ยนเป็นประโยคเดียวกับแถว `CREDIT_PAYMENT_EXCEEDS_BALANCE` / `RETURN_PRICE_MISMATCH` ใน §8.1 (เจ้าของโปรเจกต์รับรอง 2026-10-07) แล้ว — ฝั่งเครื่อง (`OVERPAYMENT_NOT_ALLOWED`) ก็ใช้ประโยคเดียวกัน · `สต็อกไม่พอ` และ `เลขที่ใบเสร็จซ้ำ กรุณาทำรายการใหม่` ยังเหมือนเดิม

### 8.1 Error ที่เป็น **ของใหม่** (ไม่มีใน `db.js`)

ทั้ง 30 ตัวนี้ (ก่อน #443 PR3 — PR3 เพิ่มอีก 4 code + เหตุผลของ `WEAK_PASSWORD`) เป็นพฤติกรรมที่ระบบเดิม **ไม่มี** จึงไม่มีข้อความไทยให้ลอก

> **สถานะ 2026-09-04 — ข้อความชั่วคราว ผ่านเจ้าของโปรเจกต์แล้ว ~~ยังไม่ผ่านคนหน้าร้าน~~** · 🔄 **2026-10-07: รับรองรวมถ้อยคำหน้าร้าน 2026-10-07 (เจ้าของโปรเจกต์ พูดแทนร้าน) — ไม่แก้คำ**
> ข้อความในคอลัมน์ *ข้อความไทย* ด้านล่าง **agent เป็นคนร่าง** ไม่ได้ลอกมาจาก `db.js`
> (ไม่มีต้นฉบับให้ลอก) เจ้าของโปรเจกต์รับไว้เพื่อไม่ให้ block การ implement
>
> ~~🔴 **ตัวเหล่านี้ขึ้นที่หน้าร้านตอนมีลูกค้ายืนรอ ต้องให้พ่อแม่/คนขายอ่านแล้วแก้คำก่อนใช้จริง:**~~ ✅ **รับรองรวมถ้อยคำหน้าร้าน 2026-10-07 (เจ้าของโปรเจกต์ พูดแทนร้าน) — ข้อความเดิม ไม่แก้คำ:**
> `DEVICE_ROLE_FORBIDDEN` · `TENANT_SUSPENDED` · ~~`OFFLINE_NOT_ALLOWED`~~ (ยกเลิก 2026-09-15, D3 #240 — ไม่มี `offlineOk` แล้ว) · `SALE_NOT_IN_OPEN_SHIFT` (#145)
>
> **2026-09-15 (#145, #163):** เจ้าของโปรเจกต์เลือกข้อความจากร่างของ agent ให้ `SALE_NOT_IN_OPEN_SHIFT`
> และ error ของการจัดการเครื่องสี่ตัว (`POS_DEVICE_EXISTS` · `DEVICE_NO_EXHAUSTED` · `DEVICE_ALREADY_RETIRED` ·
> `PHYSICAL_CASH_REQUIRED` — owner เห็นเท่านั้น) · หน้า login คงข้อความเดียว `เข้าสู่ระบบไม่สำเร็จ` สำหรับ 401
> ทุกแบบ (ไม่บอกว่าผิดที่ชื่อ/รหัส/เครื่อง กันการเดาชื่อผู้ใช้) ส่วน `TENANT_SUSPENDED` / `RATE_LIMITED` ยังแสดงข้อความเฉพาะ
>
> **2026-09-17 (#268, F10):** เจ้าของโปรเจกต์เคาะข้อความไทยชุด Option A สำหรับ 5 error code ใหม่ของ Phase 2
> (`DOC_NUMBER_REQUIRED`, `DOC_NUMBER_INVALID`, `VOID_NEEDS_ONLINE`, `CLIENT_ID_REUSED`, `DEVICE_HAS_UNSYNCED_OPS`)
> และ 13 จุด UI ของ Phase 2 (ดู §8.1.1)

| HTTP | code | ข้อความไทย (ร่าง) | เป็นของใหม่เพราะ |
|---|---|---|---|
| 409 | `PO_ALREADY_RECEIVED` | `ใบสั่งซื้อนี้รับของแล้ว` | โค้ดเดิม **ไม่มี status guard** — รับของซ้ำได้และสต็อกบวกซ้ำ (บั๊กที่ควรปิด) |
| 409 | `DUPLICATE_PART_NO` | `รหัสอะไหล่นี้มีอยู่แล้ว` | โค้ดเดิม **ไม่ throw** — `add()` คืน `null`, `update()` คืน `false` แล้ว UI จัดการเอง |
| 409 | `TOTAL_MISMATCH` | `ยอดเงินไม่ตรงกัน กรุณาทำรายการใหม่` | ยอดที่ client ส่งกับที่ server คำนวณต่างกันเกิน 0.01 (ดู §1.4) |
| 409 | ~~`OFFLINE_NOT_ALLOWED`~~ | ~~`สินค้านี้ขายตอนออฟไลน์ไม่ได้`~~ | ~~ขายสินค้าที่ไม่ผ่านเกณฑ์ `offlineOk` ขณะออฟไลน์ (เฟส 2)~~ · **ยกเลิก 2026-09-15 (D3, #240):** ไม่มี `offlineOk` แล้ว — error เฟส 2 และข้อความไทยทั้งหมดอยู่ที่ `08_PHASE2_SPEC.md` §18 |
| 403 | `TENANT_SUSPENDED` | `ร้านนี้ถูกระงับการใช้งาน` | ร้านถูกระงับ/เลิกใช้ (ADR-0003) — ของเดิมไม่มีสถานะร้าน ไม่มีบทจะเจอเคสนี้ |
| 403 | `DEVICE_ROLE_FORBIDDEN` | `เครื่องนี้ขายของไม่ได้` | เครื่อง `backoffice` พยายามทำงานที่จำกัดเฉพาะเครื่อง `pos` (ADR-0004) — ของเดิมมีเครื่องเดียว ไม่มีแนวคิด "เครื่องนี้ทำไม่ได้" |
| 429 | `RATE_LIMITED` | `ระบบกำลังทำงานหนัก กรุณารอสักครู่` | เกินโควตาต่อ tenant (ADR-0006) — ต้องมี header `Retry-After` ด้วยเสมอ |
| 409 | `DOC_NUMBER_EXHAUSTED` | `เลขที่เอกสารของเครื่องนี้ครบ 9,999 ใบในเดือนนี้แล้ว ออกเอกสารต่อไม่ได้ กรุณาติดต่อทีมงาน` — **เจ้าของโปรเจกต์รับรอง 2026-10-07** (agent ร่าง · ร่างใหม่ — `เลขที่เอกสาร` ตามคำของ `DOC_NUMBER_REQUIRED` · `ติดต่อทีมงาน` ตามคำของ `TEMP_PASSWORD_EXPIRED` (หน้าร้านแก้เองไม่ได้ ต้องรอเดือนใหม่หรือเพิ่มเครื่อง)) | เลขเอกสาร 4 หลักของเครื่องหนึ่งเต็มภายในเดือนเดียว (ADR-0007 สั่งให้ error ชัด ๆ ห้ามวนกลับ `0001` เพราะจะชนใบที่พิมพ์ไปแล้ว) — ของเดิมออกเลขสุ่ม ไม่มีเพดาน · **#19 คืนข้อความอังกฤษไว้ก่อน** ไม่แต่งไทยเอง เพราะ `CLAUDE.md` ห้ามคิดข้อความไทยใหม่ · 9,999 ใบ/เดือน/เครื่อง ไม่น่าเกิดที่ร้านนี้ แต่ถ้าเกิดคือขายไม่ได้จนกว่าจะขึ้นเดือนใหม่ |
| 409 | `SALE_HAS_RETURNS` | `บิลนี้มีการคืนสินค้าแล้ว ไม่สามารถยกเลิกได้` — **เจ้าของโปรเจกต์รับรอง 2026-10-07** (agent ร่าง · ลอกตรงตัวจากข้อความที่ client ใช้อยู่แล้วกับเคสเดียวกัน (`sales_repository.dart` / `api_sales_repository.dart` void ออฟไลน์ — เป็นร่างของ agent ตอน #276 ไม่ใช่ของ `db.js` ซึ่งไม่มีปุ่ม void)) | `POST /sales/:id/void` กับบิลที่มีใบลดหนี้แล้ว — ถ้าปล่อยให้ void จะคืนสต็อกซ้ำกับที่ใบลดหนี้คืนไปแล้ว · ของเดิมไม่มีปุ่ม void จึงไม่มีเคสนี้ · **#23 คืนข้อความอังกฤษไว้ก่อน** ไม่แต่งไทยเอง |
| 409 | `SALE_NOT_IN_OPEN_SHIFT` | `บิลนี้ไม่ได้อยู่ในกะที่เปิดอยู่ ยกเลิกบิลไม่ได้ กรุณาทำรายการคืนสินค้า (ใบลดหนี้) แทน` — เจ้าของโปรเจกต์เลือก 2026-09-15 (#145) · รับรองรวมถ้อยคำหน้าร้าน 2026-10-07 (เจ้าของโปรเจกต์ พูดแทนร้าน) | `POST /sales/:id/void` กับบิลที่ `shift_id` ไม่ใช่กะที่เปิดอยู่ของเครื่องนี้ (กะที่ปิดแล้ว, กะของเครื่องอื่น, หรือบิลนำเข้าที่ไม่มีกะ) — ถ้าปล่อยให้ void รายงานปิดกะที่นับเงินไปแล้วจะเปลี่ยนย้อนหลัง และลิ้นชักที่เงินออกจริงไม่มีรายการเงินออก (#94) · ทางที่ถูกคือออกใบลดหนี้ ซึ่งลงกะปัจจุบัน (ต้องมีกะเปิดอยู่ — ไม่งั้นใบลดหนี้เงินสดได้ `409 NO_OPEN_SHIFT`, #100) · ของเดิมไม่มีปุ่ม void จึงไม่มีเคสนี้ · **#94 คืนข้อความอังกฤษไว้ก่อน** ไม่แต่งไทยเอง · ข้อความควรบอกให้ไปออกใบลดหนี้ |
| 409 | `SALE_ID_REUSED` | `รหัสรายการซ้ำกับรายการอื่น กรุณาตรวจสอบ` — **เจ้าของโปรเจกต์รับรอง 2026-10-07** (agent ร่าง · ลอกตรงตัวจาก `CLIENT_ID_REUSED` (รับรองแล้ว #268) — เคสเดียวกัน และ `/sync/push` ก็รายงาน `SALE_ID_REUSED` ด้วย code/ข้อความนี้อยู่แล้ว) | §3.1 บอกว่า `id` ที่ client สร้างคือ natural idempotency key → ยิงซ้ำด้วย `id` เดิม **และยอดเท่าเดิม** server คืนบิลเดิมให้ (ไม่ใช่ error ไม่ใช่ตัดสต็อกซ้ำ) แต่ถ้า `id` เดิม **ยอดต่าง** = คนละบิลที่ใส่ `id` ชนกัน ถ้าเงียบไว้เท่ากับทำเงินของบิลใหม่หาย · เดิม `POST /sales` ชน PK แล้วเป็น **500** ซึ่งทำให้พนักงานตีบิลใหม่ = ขายซ้ำ · **#20 คืนข้อความอังกฤษไว้ก่อน** |
| 409 | `SHIFT_ALREADY_CLOSED` | `กะนี้ปิดไปแล้ว ปิดซ้ำไม่ได้ — ถ้าจะขายต่อ กรุณาเปิดกะใหม่` — **เจ้าของโปรเจกต์รับรอง 2026-10-07** (agent ร่าง · ร่างใหม่ — `เปิดกะใหม่` ตามชื่อปุ่มหน้าลิ้นชัก (§8.1.1)) | `POST /shifts/close` กับกะที่ปิดไปแล้ว — `physical_cash` คือเงินที่นับจริง กดซ้ำแล้วทับค่าเดิมเงียบ ๆ โดยไม่มีร่องรอย (idempotency key คนละใบกันจึงกันไม่ได้) · ของเดิม `closeShift()` ใน `shifts_repository.dart` **ไม่ throw** แค่เขียนทับค่าเดิม จึงไม่มีข้อความไทยให้ลอก · **ใช้ `DRAWER_CLOSED` ไม่ได้** — ข้อความไทยของ code นั้นพูดถึง“บันทึกรายการเงินเพิ่ม” ซึ่งเป็นคนละการกระทำ · **#28 คืนข้อความอังกฤษไว้ก่อน** |
| 409 | `CREDIT_LIMIT_EXCEEDED` | `เกินวงเงินเครดิต! ยอดค้างของช่างจะเกินวงเงิน กรุณาเลือกวิธีชำระอื่น` — **เจ้าของโปรเจกต์รับรอง 2026-10-07** (agent ร่าง · ขึ้นต้นด้วยคำเดิม `เกินวงเงินเครดิต!` ของ dialog (`checkout_screen.dart`) · ขึ้นเฉพาะเมื่อถาม dialog ไม่ได้ (ไม่มี `details`) จึงไม่ชวนให้ "ยืนยัน" ซึ่งไม่มีปุ่มให้กด — flow dialog + `overrideCreditLimit` ไม่เปลี่ยน) | ส่งเฉพาะเมื่อ `paymentMethod = 'เครดิตช่าง'` **และ** `credit_balance + total > credit_limit` **และ** body ไม่มี `overrideCreditLimit: true` — `details { creditLimit, creditBalance, newBalance }` · ของเดิมไม่ใช่ error แต่เป็น confirm dialog (`checkout_screen.dart:567` — ดู §8.2) client จึงแสดง dialog เดิมแล้วส่งบิลซ้ำพร้อม flag; server จึงเขียน `audit_log` (`sale.credit_limit_override`) · **#21 คืนข้อความอังกฤษไว้ก่อน** ไม่แต่งไทยเอง |
| 409 | `CREDIT_PAYMENT_EXCEEDS_BALANCE` | `จำนวนเงินเกินยอดค้างของช่าง กรุณาตรวจจำนวนเงินแล้วลองใหม่` — **เจ้าของโปรเจกต์รับรอง 2026-10-07** (agent ร่าง · ใช้คำเดิม `เกินยอดค้าง` ของ dialog (`mechanics_screen.dart`) · ขึ้นเฉพาะเมื่อถาม dialog ไม่ได้ จึงไม่ชวนให้ "ยืนยัน" — flow `allowOverpayment` ไม่เปลี่ยน) | `POST /mechanics/:id/credit-payments` ที่ `amount > credit_balance` และ body ไม่มี `allowOverpayment: true` — `details { creditBalance, amount, overpayBy }` · ของเดิมไม่ใช่ error แต่เป็น confirm dialog (`mechanics_screen.dart:1331` — *“จำนวนเงิน X เกินยอดค้าง Y ยืนยันรับเงิน?”*) client จึงแสดง dialog เดิมแล้วส่งซ้ำพร้อม flag; server เขียน `audit_log` (`mechanic.credit_payment_overpayment`) · จำเป็นเพราะ AC สั่ง `GREATEST(0, …)` ซึ่งเป็นรูปเดียวกับบั๊กเงินของ #22: clamp บน input ที่ไม่ได้ตรวจ เปลี่ยนการพิมพ์ผิด 100,000 แทน 1,000 ให้กลายเป็นหนี้ที่หายไปเงียบ ๆ พร้อมใบเสร็จของเงินที่ไม่มีใครยื่นให้ · **#24 คืนข้อความอังกฤษไว้ก่อน** ไม่แต่งไทยเอง |
| 409 | `CREDIT_PAYMENT_ID_REUSED` | `รหัสรายการซ้ำกับรายการอื่น กรุณาตรวจสอบ` — **เจ้าของโปรเจกต์รับรอง 2026-10-07** (agent ร่าง · ลอกตรงตัวจาก `CLIENT_ID_REUSED` (รับรองแล้ว #268) — เคสเดียวกัน) | คู่ของ `SALE_ID_REUSED` — `POST /mechanics/:id/credit-payments` รับ `id` ที่ client สร้าง (`newUuid()`) เป็นด่านกันซ้ำชั้นที่สองต่อจาก `Idempotency-Key`: ยิงซ้ำด้วย `id` เดิม**และ**ช่าง/ยอด/วิธีจ่ายเท่าเดิม = server คืนรายการเดิม ถ้าไม่ตรง = คนละรายการที่ `id` ชนกัน (บั๊กฝั่ง client) ถ้าเงียบไว้เท่ากับทำเงินของรายการใหม่หาย · **#24 คืนข้อความอังกฤษไว้ก่อน** |
| 409 | `RETURN_PRICE_MISMATCH` | `ราคาคืนไม่ตรงกับราคาที่ขายจริง กรุณาค้นหาบิลแล้วทำรายการคืนใหม่อีกครั้ง` — **เจ้าของโปรเจกต์รับรอง 2026-10-07** (agent ร่าง · ต้นประโยคจากข้อความที่ `/sync/push` ส่งอยู่แล้ว (`sync.service.ts`, ยังไม่รับรอง — ดูหมายเหตุ §8) + บอกทางทำต่อ) | ราคาบนบรรทัดใบลดหนี้ไม่ตรงกับราคาที่ `sale_items` ของบิลแม่ขายจริง — `details { lines: [{ productId, price, soldAt[] }] }` · ของเดิม client เป็นคนคิดเงินคืนเอง (`returns_repository.dart` เอา `price` ที่ส่งมาคูณตรง ๆ) จึงไม่มีเคสนี้ แต่บน server ถ้าเชื่อราคาจาก client เครื่อง `pos` จะออกใบลดหนี้ 999,999 บาทจากบิล 85 บาทได้ แล้ว `GREATEST(0, …)` กลบให้เงียบ (ยอดค้างช่างกลายเป็น 0 โดยไม่ error) · บิลเดียวขายของชิ้นเดียวกันได้สองราคา “ราคาของสินค้านี้บนบิล” จึงเป็นเซ็ตไม่ใช่ค่าเดียว — server จึง**ปฏิเสธ** ไม่ใช่แก้ราคาให้เงียบ ๆ · **#22 คืนข้อความอังกฤษไว้ก่อน** ไม่แต่งไทยเอง |
| 409 | `REFUND_METHOD_NOT_ALLOWED` | `บิลนี้ไม่มีช่าง หักจากเครดิตไม่ได้ กรุณาเลือกคืนเป็นเงินสดหรือโอน` — **เจ้าของโปรเจกต์รับรอง 2026-10-07** (agent ร่าง · ร่างใหม่ — ตัวเลือกคืนเงินตามหน้าจอ (`เงินสด` / `โอน`)) | `refundMethod = 'หักจากเครดิต'` กับบิลที่ไม่มี `mechanic_id` — ไม่มีเครดิตให้หัก ใบลดหนี้จะบันทึกว่าหักจากเครดิตทั้งที่ไม่ได้หักอะไร และรายงานปิดกะก็ไม่นับเป็นเงินสด เงินหายทั้งสองทาง · หน้าจอเดิมเปิดตัวเลือกนี้เฉพาะบิลที่มีช่าง (`returns_screen.dart:904`) จึงไม่มีเคสนี้ · whitelist ใน DTO มองไม่เห็นบิล ต้องเช็คหลัง `lockSale` · **#22 คืนข้อความอังกฤษไว้ก่อน** |
| 409 | `PO_CANCELLED` | `ใบสั่งซื้อนี้ถูกยกเลิกแล้ว รับของไม่ได้ — ถ้าได้รับของจริง กรุณาสร้างใบสั่งซื้อใหม่` — **เจ้าของโปรเจกต์รับรอง 2026-10-07** (agent ร่าง · ร่างใหม่ — ต้นประโยคตามแบบ `PO_ALREADY_RECEIVED` (`ใบสั่งซื้อนี้รับของแล้ว`)) | `POST /purchase-orders/:id/receive` กับ PO ที่ `status = 'cancelled'` — ถ้าปล่อยให้รับ สต็อกและต้นทุนเฉลี่ยจะขยับจากใบที่ร้านบอกว่ายกเลิกแล้ว · ของเดิมไม่มี status guard แต่หน้าจอซ่อนปุ่มรับของของ PO ที่ไม่ใช่ `open` จึงไม่มีเคสนี้ · **#26 คืนข้อความอังกฤษไว้ก่อน** (`This purchase order is cancelled and cannot be received.`) |
| 409 | `QUOTE_ALREADY_CONVERTED` | `ใบเสนอราคานี้แปลงเป็นการขายแล้ว — ล้างตะกร้าแล้วเริ่มใหม่` — **เจ้าของรับรอง 2026-10-03 (#27, PR #574)** | `POST /quotes/:id/convert` (และตั้งแต่ 2026-10-03 `POST /sales` + `quoteId`) ด้วย `id` บิลที่ไม่ใช่บิลที่ใบนี้แปลงไปแล้ว หรือ `PATCH` ใบที่แปลงแล้ว — `details { convertedSaleId }` · ของเดิมแปลงโดยตั้ง status แล้วโยนตะกร้าไป Checkout ไม่มี guard จึงแปลงซ้ำเป็นบิลที่สองได้ · ข้อความหน้าจอเดิม `ใบนี้แปลงเป็นการขายแล้ว แก้ไขไม่ได้` พูดถึงการแก้ไขเท่านั้น ใช้กับการแปลงซ้ำไม่ได้ · ~~#27 คืนข้อความอังกฤษไว้ก่อน~~ ไทยรับรองแล้ว 2026-10-03 |
| 409 | `QUOTE_CONVERTED_NOT_DELETABLE` | `ใบเสนอราคานี้แปลงเป็นการขายแล้ว ลบไม่ได้` — **เจ้าของรับรอง 2026-10-03 (#27, PR #574)** | `DELETE /quotes/:id` กับใบที่ `status = 'converted'` — `details { convertedSaleId }` · เจ้าของตัดสิน 2026-10-03 (#27 ข้อ 2): ใบที่แปลงแล้วคือหลักฐานว่าบิลขายมาจากอะไร · หน้าจอซ่อนปุ่มลบของแถวที่แปลงแล้ว ข้อความนี้จึงเห็นเฉพาะเมื่อ cache ยังบอกว่า open แต่ server แปลงไปแล้ว · "ล้างเก่า" ยังลบใบแปลงแล้วที่เก่าได้ |
| 409 | `MECHANIC_HAS_BALANCE` | `ช่างยังมียอดค้างชำระ — รับชำระให้ครบก่อนลบ` — **เจ้าของรับรอง 2026-10-03 (PR #578)** | `DELETE /mechanics/:id` กับช่างที่ `credit_balance > 0` — `details { creditBalance }` · เจ้าของตัดสิน 2026-10-03: ห้ามลบช่างที่ยังค้างชำระ (หนี้จะหายจากหน้าจอและยอดค้างรวม) · เครื่องที่รู้ยอดแสดง `ช่างยังมียอดค้างชำระ ฿X — รับชำระให้ครบก่อนลบ` (**เจ้าของรับรอง 2026-10-03 (PR #578)**) · หน้าจอปฏิเสธล่วงหน้าไม่เปิดกล่องยืนยัน |
| 409 | `DRAWER_INSUFFICIENT_CASH` | `เงินในลิ้นชักไม่พอ` — **เจ้าของรับรอง 2026-10-03 (PR #580)** | `POST /shifts/current/entries` `type='out'` ที่ `amount` มากกว่าเงินที่ลิ้นชักควรมีตอนนี้ — `details { expectedCash }` · เจ้าของตัดสิน 2026-10-03 (ภาพหน้าจอ mob04: เปิด ฿2,000 แล้วเอาออก ฿1,000 + ฿1,000 + ฿500 จน "เงินในลิ้นชักที่ควรมี" ติดลบ ฿-500): **ปฏิเสธ** ไม่ใช่แค่เตือน · เงินเข้า (`in`) ไม่จำกัด · ยอดที่ควรมีคือกฎเดียวกับ closing report (`server/src/reports/drawer-cash.sql.ts`) และฝั่ง client `ShiftsRepository.drawerCash` — **นับตามกะ** (เจ้าของตัดสิน 2026-10-03 แทนหน้าต่างเวลา #452: เงินที่รับ/จ่ายระหว่างกะเปิดเป็นของกะนั้น แม้ข้ามเที่ยงคืน; fixture ร่วม `fixtures/drawer-cash/agreement.json`) · เครื่องที่รู้ยอดแสดง `เงินในลิ้นชักไม่พอ (มี ฿X)` (**เจ้าของรับรอง 2026-10-03 (PR #580)**) · หน้าจอปฏิเสธล่วงหน้าโดยไม่เรียก repo · 🔴 **`drawer.entry` ที่ replay ผ่าน `/sync/push` ไม่ถูกปฏิเสธ** — เงินออกจากลิ้นชักไปแล้วตอนออฟไลน์ (หลักเดียวกับ `quote_conflict`) · client ออฟไลน์ตรวจกับยอดในเครื่องก่อนเข้าคิว |
| 409 | `QUOTE_EXPIRED` | `ใบเสนอราคาหมดอายุแล้ว — ทำซ้ำ (ต่ออายุ) ก่อนขาย` — **เจ้าของรับรอง 2026-10-03 (#27, PR #574)** | `POST /quotes/:id/convert` (และตั้งแต่ 2026-10-03 `POST /sales` + `quoteId`) กับใบที่ `valid_until < now()` (`QuoteRowStatus.isExpired`) — `details { validUntil }` · หน้าจอเดิมซ่อนปุ่ม "→ ขาย" ของใบหมดอายุ จึงไม่มีข้อความให้ลอก · ทางออกที่หน้าจอมีอยู่แล้วคือ "ทำซ้ำ (ต่ออายุใหม่)" · ~~#27 คืนข้อความอังกฤษไว้ก่อน~~ ไทยรับรองแล้ว 2026-10-03 |
| 409 | `POS_DEVICE_EXISTS` | `ร้านมีเครื่องขายอยู่แล้ว 1 เครื่อง กรุณาปลดเครื่องขายเดิมก่อนเพิ่มเครื่องใหม่` — เจ้าของโปรเจกต์เลือก 2026-09-15 (#163) · รับรอง 2026-10-07 | `POST /devices` `role='pos'` ขณะร้านมีเครื่อง `pos` ที่ยังไม่ retire (index `one_pos_per_tenant`, ADR-0004) — `details { deviceId }` · ของเดิมมีเครื่องเดียว ไม่มีแนวคิดเพิ่มเครื่อง · ทางออกบนหน้าจอคือ "ย้ายเครื่องขาย" = retire เครื่องเดิมก่อน · **#144 คืนข้อความอังกฤษไว้ก่อน** |
| 409 | `DEVICE_NO_EXHAUSTED` | `เพิ่มเครื่องไม่ได้ ร้านใช้เลขเครื่องครบ 99 เครื่องแล้ว` — เจ้าของโปรเจกต์เลือก 2026-09-15 (#163) · รับรอง 2026-10-07 | `device_no` เป็น 2 หลักในเลขเอกสาร (1..99) และห้ามใช้ซ้ำแม้เครื่องเดิม retire แล้ว (ADR-0004/0007) — เครื่องที่ 100 ของร้านสร้างไม่ได้ · ไม่น่าเกิดที่ร้านนี้ · **#144 คืนข้อความอังกฤษไว้ก่อน** |
| 409 | `DEVICE_ALREADY_RETIRED` | `เครื่องนี้ถูกปลดไปแล้ว` — เจ้าของโปรเจกต์เลือก 2026-09-15 (#163) · รับรอง 2026-10-07 | `POST /devices/{id}/retire` กับเครื่องที่ retire ไปแล้ว — `details { retiredAt }` · ถ้าเงียบไว้ `retired_at` และ audit จะถูกเขียนทับ · ของเดิมไม่มีเครื่อง จึงไม่มีเคสนี้ · **#144 คืนข้อความอังกฤษไว้ก่อน** |
| 409 | `PHYSICAL_CASH_REQUIRED` | `เครื่องนี้ยังมีกะเปิดอยู่ กรุณานับเงินในลิ้นชักและกรอกยอดก่อนปลดเครื่อง` — เจ้าของโปรเจกต์เลือก 2026-09-15 (#163) · รับรอง 2026-10-07 | `POST /devices/{id}/retire` ไม่ส่ง `physicalCash` ขณะเครื่องนั้นมีกะเปิดอยู่ — `details { shiftId }` · ADR-0004 สั่งปิดกะค้างใน transaction เดียวกับ retire โดยบันทึกเงินที่ owner นับ · ถ้าตั้งเป็น 0 ให้เอง ใบปิดกะจะขาดเงินเท่ายอดทั้งวัน (เหตุผลเดียวกับ `POST /shifts/close` ที่บังคับ `physicalCash`) · client ควรถามยอดนับเงินแล้วส่งซ้ำด้วย `Idempotency-Key` ใหม่ · **#144 คืนข้อความอังกฤษไว้ก่อน** |
| 400 | `DOC_NUMBER_REQUIRED` | `จำเป็นต้องระบุเลขที่เอกสาร` — เจ้าของโปรเจกต์เลือก 2026-09-17 (#268 Option A) | client ไม่ส่งเลขเอกสาร (RC/CN) หลังปิด fallback (C16) · ADR-0007 / Phase 2 |
| 400 | `DOC_NUMBER_INVALID` | `รูปแบบเลขที่เอกสารไม่ถูกต้อง` — เจ้าของโปรเจกต์เลือก 2026-09-17 (#268 Option A) | client ส่งเลขเอกสารผิด format / ผิด prefix / นอกช่วง 0001–9999 · ADR-0007 / Phase 2 |
| 409 | `VOID_NEEDS_ONLINE` | `บิลออนไลน์สามารถยกเลิกได้เมื่อเชื่อมต่ออินเทอร์เน็ตเท่านั้น` — เจ้าของโปรเจกต์เลือก 2026-09-17 (#268 Option A) | บิลที่สร้างตอนออนไลน์ต้อง void ตอนออนไลน์เท่านั้น ห้าม void ออฟไลน์ · Phase 2 (§18) |
| 409 | `CLIENT_ID_REUSED` | `รหัสรายการซ้ำกับรายการอื่น กรุณาตรวจสอบ` — เจ้าของโปรเจกต์เลือก 2026-09-17 (#268 Option A) | `client_id` (natural key) ซ้ำกับรายการอื่นแต่ payload ต่างกัน · Phase 2 · ออนไลน์ `POST /shifts/open` ก็ใช้ code นี้เมื่อ `id` ซ้ำแต่ `startingCash` ต่าง |
| 409 | `DEVICE_HAS_UNSYNCED_OPS` | `เครื่องนี้ยังมีรายการขายค้างส่ง กรุณาเชื่อมต่อเน็ตเพื่อส่งข้อมูลก่อนปลดเครื่อง` — เจ้าของโปรเจกต์เลือก 2026-09-17 (#268 Option A) | `POST /devices/:id/retire` ขณะยังมี unsynced ops ใน outbox และไม่ได้ force · ADR-0004 / Phase 2 |
| 400 | `WEAK_PASSWORD` | `รหัสผ่านไม่ผ่านเกณฑ์ ต้องมีอย่างน้อย 12 ตัวอักษร` — เจ้าของโปรเจกต์เลือก 2026-09-21 (#364) | ~~`POST /platform/tenants` ที่ `ownerPassword` ว่าง หรือสั้นกว่า 12 ตัวอักษร~~ — **ตั้งแต่ #443 PR3 (2026-09-27) `POST /platform/tenants` ไม่รับ `ownerPassword` แล้ว (ส่งมา → `400 OWNER_PASSWORD_NOT_ACCEPTED`)**; ข้อความนี้ยังใช้กับ `too_short` ของ `POST /auth/change-password` (แถวถัดไป) และ `bootstrap:admin` · เดิม: เกณฑ์เดียวกับ `bootstrap:admin` (#337) จากฟังก์ชันเดียวกัน (`common/password.ts` → `passwordPolicyViolation` / `MIN_PASSWORD_LENGTH`) · ปฏิเสธ**ก่อน** hash argon2 และ**ก่อน**เปิดธุรกรรม จึงไม่มี tenant/owner ค้าง · **ไม่ขึ้นที่หน้าร้าน** — เห็นเฉพาะคนที่ provision ร้าน (`message` เป็นอังกฤษสำหรับ ops) จึงไม่ต้องรอเจ้าของร้านเคาะคำ |
| 400 | `INVALID_TENANT_ID` | `รหัสร้านไม่ถูกต้อง` — **เจ้าของโปรเจกต์รับรอง 2026-10-07** (#443 PR2, 2026-09-27) | `:id` ของ `PATCH /platform/tenants/{id}/status`, `POST /platform/tenants/{id}/devices/{deviceId}/enrol-code` และ `GET /platform/tenants/{id}` ไม่ใช่รูปแบบ UUID — ของเดิม (`updateStatus`) ปล่อยให้ Postgres ปฏิเสธเองด้วย `22P02` ซึ่งกลายเป็น `500` ไม่ใช่ `400` (พบและแก้พร้อมกันตอนเพิ่ม endpoint ใหม่สองตัว, #443 PR2) · ตรวจรูปแบบ**ก่อน**ทุกคำสั่ง SQL เสมอ (CLAUDE.md: validate first) · **ไม่ขึ้นที่หน้าร้าน** — เห็นเฉพาะ platform admin, `message` จริงเป็นอังกฤษสำหรับ ops · **#621 (เจ้าของโปรเจกต์เลือก 2026-10-06):** UUID ตัวพิมพ์ใหญ่ก็ได้ `400 INVALID_TENANT_ID` บนทุก route ของ platform ที่มี `{id}` (ไม่ normalise) เหมือน id ของ entity (#616) |
| 409 | `DEVICE_ALREADY_ENROLLED` | `เครื่องนี้ผูกกับบัญชีไปแล้ว หรือถูกปลดไปแล้ว ออกโค้ดใหม่ไม่ได้` — **เจ้าของโปรเจกต์รับรอง 2026-10-07** (#443 PR2, 2026-09-27) | `POST /platform/tenants/{id}/devices/{deviceId}/enrol-code` กับ device ที่มี `token_hash` แล้ว (เคยผูกเครื่องผ่าน `POST /auth/device`) หรือ `retired_at` ไม่เป็น null — endpoint นี้ออกโค้ดใหม่ได้เฉพาะ device ที่**ยังไม่เคยผูกเครื่องเลย**เท่านั้น (ต่างจาก `POST /devices` ที่สร้าง device ใหม่ทั้งแถว) ไม่งั้นจะกลายเป็นทางเข้าไปสวมสิทธิ์เครื่องที่ร้านใช้งานอยู่แล้วโดย platform admin · **ไม่ขึ้นที่หน้าร้าน** — เห็นเฉพาะ platform admin, `message` จริงเป็นอังกฤษสำหรับ ops |
| 409 | `DEVICE_NOT_ENROLLED` | — ไม่มีข้อความไทย (ops เห็นเท่านั้น, `message` อังกฤษ) | `POST /platform/tenants/{id}/devices/{deviceId}/replace` (#476) กับเครื่องที่ยังไม่เคยผูก — ยังไม่มีอะไรหาย ใช้ `enrol-code` ออกรหัสใหม่แทน (ไม่เผาเลขเครื่อง F8) |
| 409 | `DEVICE_HAS_OPEN_SHIFT` + `details.shiftId` | — ไม่มีข้อความไทย (ops เห็นเท่านั้น, `message` อังกฤษ) | `…/replace` (#476) เมื่อเครื่องยังมีกะเปิดอยู่ — ส่งซ้ำพร้อม `force: true` + `note` เพื่อ archive กะนั้นแบบไม่นับเงิน (`auto_archived` + `shift_uncounted`) · route นี้ใช้ `DEVICE_HAS_UNSYNCED_OPS`, `DEVICE_ALREADY_RETIRED`, `DEVICE_NO_EXHAUSTED`, `DEVICE_NOT_FOUND` ตัวเดียวกับฝั่งร้านด้วย แต่ `message` เป็นอังกฤษ |
| 400 | `WEAK_PASSWORD` + `details.reason` | `required` → `กรุณากรอกรหัสผ่านใหม่` · `too_short` → ข้อความ #364 เดิม · `too_long` → `รหัสผ่านยาวเกินไป ต้องไม่เกิน 128 ตัวอักษร` · `common` → `รหัสผ่านนี้เดาง่ายเกินไป กรุณาตั้งรหัสอื่น` (แก้ 2026-10-01 — **เจ้าของโปรเจกต์รับรอง 2026-10-01**: ตัด "หรือมีชื่อร้านอยู่ในรหัส" ออก — server ตรวจแค่คำแบรนด์คงที่ `SHOP_WORDS` ไม่ใช่ชื่อร้านของ tenant · ดู §8.1.1) · `same_as_temp` → `รหัสผ่านใหม่ต้องไม่ซ้ำกับรหัสผ่านชั่วคราว` — **เจ้าของโปรเจกต์รับรอง 2026-10-07** (#443 PR3, 2026-09-27) | `POST /auth/change-password` — ตรวจทั้งหมด**ก่อน** argon2 hash และก่อนเปิดทรานแซกชัน (`same_as_temp` ต้องใช้ argon2 verify หนึ่งครั้ง แต่ยังไม่ hash และไม่เปิด write) · รายการรหัสยอดฮิต = SecLists top-10k กรองเฉพาะ ≥ 12 ตัว (owner ตัดสิน 2026-09-27) + ชื่อร้าน (`srisurart`/`srisurat`/`ศรีสุรัต` แบบ substring) — `server/src/common/common-passwords.ts` · `server_error_resolver.dart` `_weakPasswordReasons` |
| 401 | `TEMP_PASSWORD_EXPIRED` | `รหัสผ่านชั่วคราวหมดอายุแล้ว กรุณาติดต่อทีมงานเพื่อขอรหัสใหม่` — **เจ้าของโปรเจกต์รับรอง 2026-10-07** (#443 PR3, 2026-09-27) | `POST /auth/token` ด้วยรหัสชั่วคราวที่**ถูกต้อง**แต่เลย `temp_password_expires_at` (7 วันหลังเปิดร้าน / 24 ชม. หลังรีเซ็ต) — ตอบหลัง verify รหัสผ่านเหมือน `TENANT_SUSPENDED` จึงไม่เป็น oracle ให้คนเดารหัส · 401 ตัวเดียวที่ `AuthCubit.loginRefusalMessage` ไม่แปลงเป็น `เข้าสู่ระบบไม่สำเร็จ` |
| 403 | `PASSWORD_CHANGE_REQUIRED` | `เจ้าของร้านต้องเปลี่ยนรหัสผ่านชั่วคราวก่อน จึงจะใช้งานเครื่องนี้ได้` — **เจ้าของโปรเจกต์รับรอง 2026-10-07** (#443 PR3, 2026-09-27) | `X-Device-Token` (`DeviceTokenGuard` — `/sync/push`, `/sync/discards`) ขณะ owner ยัง `must_change_password` (owner ตัดสิน 2026-09-27 Q1) — ไม่งั้น enrolCode อย่างเดียวก็ทำงานในนาม owner ได้ก่อน owner จะเคยตั้งรหัสของตัวเอง · outbox ของเครื่อง `pos` ค้างจนกว่า owner จะเปลี่ยนรหัส |
| 400 | `OWNER_PASSWORD_NOT_ACCEPTED` | `ระบบไม่รับรหัสผ่านเจ้าของร้านจากผู้ดูแลแล้ว ระบบจะสุ่มรหัสชั่วคราวให้เอง` — เจ้าของโปรเจกต์รับรอง 2026-10-07 (#443 PR3) | `POST /platform/tenants` ที่ยังส่ง `ownerPassword` (สัญญาเก่า) — owner ตัดสิน 2026-09-27 Q6: 400 ไม่ใช่เงียบ · ops เห็นเท่านั้น |
| 404 | `OWNER_NOT_FOUND` | `ร้านนี้ไม่มีบัญชีเจ้าของร้านที่ใช้งานอยู่` — เจ้าของโปรเจกต์รับรอง 2026-10-07 (#443 PR3) | `POST /platform/tenants/{id}/owner/temp-password` กับร้านที่ไม่มี user `is_active` · ops เห็นเท่านั้น |
| 400 | `INVALID_AUDIT_LIMIT` | `จำนวนรายการต่อหน้าไม่ถูกต้อง` — **เจ้าของโปรเจกต์รับรอง 2026-10-07** (#443, 2026-10-03) | `limit` ของ `GET /platform/tenants/{id}/audit` ไม่ใช่จำนวนเต็มบวก (`0`, ติดลบ, `1.5`, `abc`, ส่ง `limit` ซ้ำสองค่า) — ตรวจ**ก่อน** clamp: ค่าที่รูปแบบถูกแต่เกิน 200 ถูกลดเป็น 200 ไม่ใช่ 400 (CLAUDE.md: validate first, then clamp) · **ไม่ขึ้นที่หน้าร้าน** — เห็นเฉพาะ platform admin |
| 400 | `INVALID_AUDIT_CURSOR` | `ตำแหน่งหน้าถัดไปไม่ถูกต้อง กรุณาเริ่มจากหน้าแรกใหม่` — **เจ้าของโปรเจกต์รับรอง 2026-10-07** (#443, 2026-10-03) | `before` ของ `GET /platform/tenants/{id}/audit` ไม่ใช่ `nextCursor` ที่ server ออกให้ (ถอด base64url ไม่ได้, เวลาไม่ใช่ไมโครวินาที/วันที่ไม่มีจริง, id เกิน bigint) — ตรวจก่อนแตะ Postgres เพื่อไม่ให้กลายเป็น `22007`/`22P02` → 500 · **ไม่ขึ้นที่หน้าร้าน** — เห็นเฉพาะ platform admin |
| 400 | `INVALID_ID` + `details.field` | `รหัสรายการไม่ถูกต้อง` — **เจ้าของโปรเจกต์รับรอง 2026-10-07** (#616, 2026-10-05) | id ของรายการ (ในบอดี้, `:param` หรือ query) ไม่ใช่ UUID ตัวพิมพ์เล็กรูปแบบ 8-4-4-4-12 — `parseUuid`/`ParseUuidPipe` (`server/src/common/ids.ts`) ตรวจ**ก่อน**ทุกคำสั่ง SQL ไม่ให้กลายเป็น `22P02` → 500 · **ตัวพิมพ์ใหญ่ถูกปฏิเสธ ไม่แปลงเป็นตัวเล็ก** (เจ้าของโปรเจกต์ตัดสิน #616) · client สร้าง id ถูกรูปแบบเสมอ จึงเห็นที่หน้าร้านเฉพาะเมื่อมีบั๊ก |
| 409 | `PAYMENT_ACCOUNT_LIMIT` | `บันทึกบัญชีรับเงินได้สูงสุด 5 บัญชี` — **เจ้าของโปรเจกต์รับรอง 2026-10-10** | `POST /payment-accounts` เมื่อร้านมีบัญชีที่ยังไม่ลบครบ 5 แล้ว (เจ้าของร้านกำหนดเพดาน 5) · ของเดิมไม่มีบัญชีรับเงิน |
| 403 | `OWNER_ONLY` | `เฉพาะเจ้าของร้านเท่านั้นที่แก้ไขบัญชีรับเงินได้` — **เจ้าของโปรเจกต์รับรอง 2026-10-10** · ที่ `PUT`/`DELETE /products/:id/image` ข้อความ server คือ `เฉพาะเจ้าของร้านเท่านั้นที่เปลี่ยนรูปสินค้าได้` — **agent ร่าง** (2026-10-10, code เดียวกัน) | `POST`/`PATCH`/`DELETE /payment-accounts` และ 🆕 `PUT`/`DELETE /products/:id/image` จาก token ที่ `role` ไม่ใช่ `owner` · code ใหม่ ไม่ใช้ `FORBIDDEN` เดิม เพราะ `FORBIDDEN` แปลว่า token ผิด audience / ไม่มีร้าน และไม่มีข้อความไทย (§8) · ทุกวันนี้ทุก user เป็น `owner` (ADR-0004 phase 2) จึงเป็นด่านกันไว้ก่อน |
| 400 | `PRODUCT_IMAGE_INVALID` | `ไฟล์รูปไม่ถูกต้อง กรุณาใช้รูป JPG, PNG หรือ WebP` — **agent ร่าง** (2026-10-10) | `PUT /products/:id/image` ที่ body ไม่ใช่ JPEG/PNG/WebP ตาม magic bytes (SVG, GIF, ข้อความ, JSON), ถอดไม่ได้หรือไฟล์ตัดครึ่ง (`failOn`), หรือเกิน 40 ล้านพิกเซล · ของเดิมไม่มีรูปสินค้า |
| 413 | `PRODUCT_IMAGE_TOO_LARGE` | `รูปใหญ่เกิน 3 MB` — **agent ร่าง** (2026-10-10) | `PUT /products/:id/image` body เกิน 3 MB (3 × 1024 × 1024 ไบต์) — ตอบจาก body parser ของ path นี้ (`app.setup.ts`) · client ย่อรูปเหลือด้านยาว ≤ 1600 px ก่อนส่งจึงไม่ควรเจอ |
| 503 | `AI_DISABLED` 🆕 | `ร้านนี้ยังไม่ได้เปิดใช้ AI ช่วยกรอก กรุณากรอกเอง` — **agent ร่าง** (2026-12-25) | `POST /ai/product-suggestions` (§3.2.1) เมื่อไม่ได้ตั้งค่า AI |
| 503 | `AI_UNAVAILABLE` 🆕 | `ตอนนี้ใช้ AI ไม่ได้ กรุณากรอกเอง` — **agent ร่าง** (2026-12-25) | AI ปิด ต่อไม่ได้ ตอบ error ไม่ยอมตอบ ตอบผิดรูปแบบ หรือ Google ไม่รับคีย์ |
| 503 | `AI_BUSY` 🆕 | `AI กำลังอ่านรูปอื่นอยู่ กรุณารอสักครู่` — **agent ร่าง** (2026-12-25) · มี `Retry-After` | มีคำขอค้างที่ AI ครบ 2 คำขอต่อ api หนึ่งตัว (หลายรูปในคำขอเดียว = 1) · ครบโควตาของ Google: `ใช้ AI ครบโควตาแล้ว กรุณารอสักครู่แล้วลองใหม่ ถ้ายังไม่ได้ให้กรอกเอง` — **agent ร่าง** (2026-12-26) |
| 504 | `AI_TIMEOUT` 🆕 | `AI ตอบช้าเกินไป กรุณากรอกเอง หรือลองใหม่` — **agent ร่าง** (2026-12-25) | เกิน `AI_TIMEOUT_MS` |
| 403 | `DEVICE_REQUIRED` 🆕 | `ต้องลงทะเบียนเครื่องนี้ก่อนจึงใช้ AI ช่วยกรอกได้` — **agent ร่าง** (2026-12-25) | `POST /ai/product-suggestions` ที่ token ไม่มี `did` |
| 409 | `SALE_PHOTO_LIMIT` 🆕 | `บิลนี้มีรูปหลักฐานครบ 5 รูปแล้ว` — **agent ร่าง** (2026-10-12) | `PUT /sales/:saleId/photos/:photoId` เมื่อบิลมีรูปหลักฐานครบ 5 รูปแล้ว — นับใต้ล็อกแถว `sales` (ส่งพร้อมกันก็ไม่เกิน 5) · `PRODUCT_IMAGE_INVALID` (เพดานพิกเซลของ route นี้ 2048 × 2048) / `PRODUCT_IMAGE_TOO_LARGE` ใช้ซ้ำบน route นี้ด้วย (`10_SALE_PHOTO_EVIDENCE.md §4.6`) · ของเดิมไม่มีรูปหลักฐาน |
| 400 | `BACKUP_ZIP_INVALID` | `ไฟล์สำรอง (.zip) ไม่ถูกต้อง — <เหตุผล>` (เหตุผลเป็นไทยสั้น ๆ เช่น `มีไฟล์ที่ไม่รู้จัก: run.sh`) — **agent ร่าง** (2026-10-10, **ไม่อยู่ใน contract — agent เพิ่ม**) | `POST /backup/import` / `POST /platform/tenants/{id}/import` ที่ส่ง `.zip` ผิดกติกา §3.10 (ไม่ใช่ zip, ไม่มี `data.json`, ไฟล์อื่นปน, path หนีโฟลเดอร์, เกินจำนวน/ขนาด, entry เสีย) — ตรวจก่อนสร้างงาน ไม่มีอะไรถูกเขียน · หน้าร้านแสดงข้อความเดิมของ `400` อื่น (§8.1.1 `ไฟล์นี้นำเข้าไม่ได้ — ข้อมูลในไฟล์ไม่ผ่านการตรวจสอบ`) ได้ |
| 400 | `PAYMENT_ACCOUNT_NOT_FOUND` | `ไม่พบบัญชีรับเงินที่เลือก กรุณาเลือกบัญชีใหม่` — **เจ้าของโปรเจกต์รับรอง 2026-10-10** | `POST /sales` (และ `POST /quotes/:id/convert`) ที่ `paymentAccountId` ไม่ใช่บัญชีของร้านนี้ (ไม่มี / ของร้านอื่น) — ตรวจก่อนล็อกช่าง/สินค้า ไม่มีสต็อกขยับ · บัญชีที่ลบแล้วของร้านนี้ยังรับ · **`/sync/push` ไม่ตอบ code นี้เด็ดขาด** (บิลจ่ายแล้วตอนออฟไลน์ → เก็บ `payment_account_id = NULL`) · ของเดิมไม่มีบัญชีรับเงิน |
| — (client-side `PosException`, ไม่ใช่ HTTP) | `DISCARD_HAS_LOCAL_DEPENDENTS` | `บิลนี้มีการคืนสินค้าหรือยกเลิกในเครื่องแล้ว ไม่สามารถทิ้งได้` — **เจ้าของโปรเจกต์รับรอง 2026-09-28** | `SyncService.discard` (#473, PR #483) ปฏิเสธการทิ้งรายการ `sale.create` ที่บิลนั้นมีใบลดหนี้หรือถูกยกเลิกในเครื่องไปแล้ว — ตรวจทั้งก่อนยิง `POST /sync/discards` และซ้ำอีกครั้งในทรานแซกชันของ `discard` เอง (กันกรณีใบลดหนี้เข้ามาระหว่างรอตอบ) · **นโยบายคือ "ปฏิเสธ" ไม่ใช่ cascade หรือคำนวณผลต่างสุทธิ** — เจ้าของโปรเจกต์ยืนยัน 2026-09-28 · **#488:** บิลที่ถูกยกเลิกออฟไลน์โดยที่ `sale.void_offline` ยังค้างคิวอยู่ **ไม่ถูกปฏิเสธ** — ทิ้งทั้งสอง op พร้อมกัน (ยอดกลับเท่าก่อนขาย); ยกเว้นเมื่อ server ตอบ `serverHasRow=true` (server มีบิลแล้ว) — ทิ้งแค่ `sale.create`, `sale.void_offline` ยังอยู่ในคิวรอส่ง · ทิ้ง `sale.void_offline` เดี่ยว ๆ = คืนสภาพบิล (ตัดสต็อก/ยอดกลับ, ล้าง `voided`) — **เว้นแต่** server ตอบ `serverHasRow=true` (บิลบน server ถูกยกเลิกแล้ว) จึงทิ้งแค่ op, บิลในเครื่องยังเป็นยกเลิก · ยอดที่คืนมาจาก delta ที่ forward write ใช้จริงหลัง clamp (ตาราง Drift `op_effects`, schema v13) จึงตรงเป๊ะ; op ที่เข้าคิวก่อน v13 ใช้การคำนวณย้อนแบบเดิม (legacy) |
| — (client-side `PosException`, ไม่ใช่ HTTP) | `DISCARD_STOCK_ALREADY_SOLD` | `สินค้าที่คืนถูกขายออกไปแล้ว ไม่สามารถทิ้งรายการนี้ได้ กรุณาปรับสต็อกก่อน` — เจ้าของโปรเจกต์รับรอง 2026-09-28 (#488) | `SyncService.discard` (#488) ปฏิเสธการทิ้ง `return.create` หรือ `sale.void_offline` เดี่ยว ๆ เมื่อการย้อนต้องตัดสต็อกที่ถูกขายออกไปแล้ว (สต็อกจะติดลบ) — ทั้งทาง delta ที่บันทึกไว้และทาง legacy · ตรวจทั้งก่อนยิง `POST /sync/discards` และซ้ำในทรานแซกชัน · **นโยบายคือ "ปฏิเสธ" ไม่ clamp ที่ 0 เงียบ ๆ** — เจ้าของโปรเจกต์ตัดสิน 2026-09-28 |

### 8.1.1 ข้อความ UI ของ Phase 2 (เคาะแล้ว 2026-09-17, #268 Option A)

ข้อความสำหรับหน้าจอและ component ใหม่ของ Phase 2 ตามที่เจ้าของโปรเจกต์เลือก (Option A):

> **2026-12-26 — ปรับแถวเก่าให้ตรงกับโค้ด:** งานปรับหน้าจอ (#857, #858, #862) เปลี่ยน emoji หน้าข้อความ (`⚠` `✓` `⬇` `📱` ฯลฯ) ในแถวด้านล่างเป็นไอคอนของปุ่ม/กล่อง ตัวข้อความไม่เปลี่ยน

| จุด UI | ข้อความไทย (Option A) | หมายเหตุ / บริบท |
|---|---|---|
| ป้าย "รอ owner" (Badge) | `รอตรวจสอบ` | รายการที่ต้องรอเจ้าของร้านตรวจสอบ (เช่น reconciles / review) |
| แถบสถานะ (Status Bar) | `ออนไลน์` / `ออฟไลน์ (ขายสำรอง)` / `กำลังส่งข้อมูล...` | สถานะการเชื่อมต่อของเครื่อง pos |
| ล็อกแท็บเดียว (Single-Tab Lock) | หัวข้อ: `ระบบ POS กำลังเปิดใช้งานในแท็บอื่น`<br>คำอธิบาย: `เพื่อป้องกันสต็อกและยอดเงินคลาดเคลื่อน กรุณาใช้แท็บเดิมที่เปิดไว้` | ป้องกันการเปิด POS ซ้อนกันหลายแท็บในเบราว์เซอร์เดียว |
| แจ้งเตือนอัปเดตรุ่นใหม่ (Update Prompt) | หัวข้อ: `มีอัปเดตระบบเวอร์ชันใหม่`<br>ปุ่ม: `อัปเดตทันที` / `ไว้ทีหลัง` | แจ้งเตือนเมื่อตรวจพบเวอร์ชันใหม่ของ Web app |
| ช่องกรอกเหตุผล void (Void Reason) | `ระบุเหตุผลในการยกเลิกบิล (จำเป็น)` | Placeholder / Label ช่องกรอกเหตุผลในการยกเลิกบิล |
| ปุ่ม Reconciliation | `ส่งเข้าระบบใหม่` / `ทิ้งรายการนี้` / `ตรวจรับทราบแล้ว` | ปุ่มดำเนินการสำหรับรายการ reconcile แต่ละสถานะ |
| ชื่อ 2 แท็บ Review | `รายการติดปัญหา / ค้างส่ง` · `รายการรอตรวจสอบ` | แท็บแยกประเภทรายการในหน้าตรวจรายการของเจ้าของร้าน |
| 5 Review Kinds (ประเภทรายการตรวจ) | 1. `ยกเลิกบิลตอนออฟไลน์`<br>2. `อนุมัติขายเกินวงเงินเครดิต`<br>3. `ปิดกะอัตโนมัติ (ไม่ได้นับเงิน)`<br>4. `เวลาเครื่องไม่ตรงกับระบบ`<br>5. `บังคับปลดเครื่องขณะมีรายการค้าง` | ประเภทรายการที่ต้องตรวจสอบความถูกต้อง |
| Review Kind ที่ 6 `receipt_renumbered` (เพิ่ม 2026-09-25) | `เลขเอกสารออฟไลน์ไม่ตรงกับระบบ` — เจ้าของโปรเจกต์รับรอง 2026-09-25 | push replay บิล/ใบลดหนี้ที่ commit ออนไลน์ไปแล้วด้วยเลขอื่น (คำตอบหาย แล้วเครื่องออกเลขออฟไลน์ใหม่) · `details { offlineNo, serverNo }` ให้ตามลูกค้าที่ถือใบเลขออฟไลน์ได้ · `frontend/lib/domain/models/review_item.dart` |
| Review Kind ที่ 8 `drawer_overdrawn_offline` (เพิ่ม 2026-10-03) | `เงินออกจากลิ้นชักเกินยอดตอนออฟไลน์` — เจ้าของโปรเจกต์รับรอง 2026-10-03 (PR #585) | push `drawer.entry` `type='out'` ที่ทำให้เงินที่ลิ้นชักควรมีของกะติดลบ — รายการถูกรับเสมอ (เงินออกจากลิ้นชักไปแล้วตอนออฟไลน์ ไม่ปฏิเสธ `DRAWER_INSUFFICIENT_CASH` แบบออนไลน์) แต่เจ้าของได้รายการตรวจหนึ่งรายการต่อรายการเงินออก (owner 2026-10-03, ต่อจาก PR #580) · ยอดที่ควรมีคือกฎเดียวกับ closing report (`expectedCashSatangOf`) · `details { opId, entryId, shiftId, amount, expectedCashBefore, expectedCashAfter }` · `frontend/lib/domain/models/review_item.dart` |
| Review Kind ที่ 9 `product_created` (เพิ่ม 2026-12-25) | `สินค้าใหม่ที่พนักงานเพิ่ม` — **agent ร่าง** (client รุ่นก่อน #855 แสดงป้ายสำรอง `รายการตรวจสอบ`) | `POST /products` โดย role ≠ `owner` (§3.2.1 ค) — สินค้าขายได้ทันที รายการนี้แค่ขอให้เจ้าของตรวจ |
| Review Kind ที่ 10 `credit_not_deducted` (เพิ่ม 2026-12-29) | `หักจากเครดิตช่างได้ไม่ครบ` — **agent ร่าง** (client ปัจจุบันแสดงป้ายสำรอง `รายการตรวจสอบ`) | คืนแบบ `หักจากเครดิต` หรือยกเลิกบิลเครดิต ขณะที่ช่างค้างน้อยกว่ายอดนั้น · `details { mechanicId, mechanicName, receiptNo, saleId, cnNo, amount, notDeducted }` · คำตอบของ `POST /returns`, `POST /sales/:id/void` และ op ทั้งสองบน push มี `creditNotDeducted` (`0.00` = หักได้ครบ) |
| Review Kind ที่ 7 `quote_conflict` (เพิ่ม 2026-10-03) | `บิลออฟไลน์จากใบเสนอราคาที่ใช้ไม่ได้แล้ว` — เจ้าของโปรเจกต์รับรอง 2026-10-03 (#27, PR #575) | push `sale.create` ที่มี `quoteId` แต่ใบเสนอราคาแปลงเป็นบิลอื่นไปแล้ว / หมดอายุก่อนวันที่ของบิล / ไม่มีแล้ว — บิลถูกรับ (ลูกค้าจ่ายเงินแล้ว) ใบเสนอราคาไม่ถูกแตะ (owner 2026-10-03, 08 §6.1) · `details { saleId, receiptNo, quoteId, reason, convertedSaleId?, validUntil? }` · `frontend/lib/domain/models/review_item.dart` |
| ป้ายปิดกะไม่ได้นับเงิน (Uncounted Shift) | `ไม่ได้นับเงินตอนปิดกะ` | ป้ายเตือนในรายงานกะที่ปิดอัตโนมัติหรือไม่ได้นับเงิน |
| หน้าจอตั้ง PIN ออฟไลน์ (Offline PIN) | หัวข้อ: `ตั้งรหัส PIN สำหรับขายออฟไลน์`<br>คำเตือน: `รหัส PIN ต้องไม่ตรงกับรหัสผ่านเข้าสู่ระบบ` | หน้าจอตั้ง PIN สำหรับใช้งานตอนออฟไลน์ |
| แถบเตือนออฟไลน์หมดอายุ (Offline Expired) | `ไม่ได้เชื่อมต่อระบบเกิน 3 วัน กรุณาต่ออินเทอร์เน็ตและเข้าสู่ระบบด้วยรหัสผ่าน` | แจ้งเตือนเมื่อเครื่องออฟไลน์เกินกำหนดเวลา 3 วัน |
| ปุ่มโหมด Degraded ที่กดไม่ได้ | ป้ายปุ่ม: `ใช้ได้เฉพาะโหมดออนไลน์`<br>Tooltip: `ฟังก์ชันนี้ต้องเชื่อมต่ออินเทอร์เน็ต` | ปุ่มฟังก์ชันที่ปิดใช้งานเมื่อระบบอยู่ในโหมด degraded / ออฟไลน์ |
| ปิดกะไม่ได้ เพราะ outbox ยังไม่ว่าง (`OUTBOX_NOT_EMPTY`, ฝั่ง client) | `ยังมี {N} รายการติดปัญหา / ค้างส่ง — ต้องส่งเข้าระบบให้หมดก่อนปิดกะ` — **เจ้าของโปรเจกต์รับรอง 2026-09-27** (#452) | `ApiShiftsRepository.closeShift` ส่ง outbox ก่อน แล้วปฏิเสธถ้ายังเหลือ op ใด ๆ (`pending`/`stuck`/`rejected` ทุก type) — 08 §11 · แทนข้อความเดิม `CASH_CREDIT_PAYMENTS_UNSENT` (นับเฉพาะรับชำระเงินสดที่ค้าง) · ใช้ชื่อแท็บ `รายการติดปัญหา / ค้างส่ง` ที่เคาะแล้วข้างบน · ปุ่มปิดกะก็ปิดเมื่อ outbox ไม่ว่าง |
| เปิดกะถัดไปหลังปิดกะ (หน้าลิ้นชัก) | หัวข้อและปุ่ม: `เปิดกะใหม่` — **เจ้าของโปรเจกต์รับรอง 2026-10-07** (#452, 2026-09-27) · คำอธิบายใช้ `กรอกเงินตั้งต้นในลิ้นชักก่อนเริ่มขาย` และช่อง `เงินตั้งต้น ฿` เดิมของฟอร์มเปิดร้าน | `cash_drawer_screen.dart` `_reopenCard` — แสดงทั้งสองแท็บเมื่อกะปัจจุบันปิดแล้ว (08 §11 หลายกะต่อวัน) · ฟอร์มเปิดร้านครั้งแรกของวันยังใช้ปุ่ม `เปิดร้าน` เดิม |
| รหัสผูกเครื่อง 8 ตัวอักษร (หน้าจัดการเครื่อง + ช่องกรอกตอนผูก) | หลังออกรหัส: `นำรหัส 8 ตัวอักษรนี้ไปกรอกที่หน้าผูกเครื่องของเบราว์เซอร์เป้าหมาย รหัสนี้มีอายุ 15 นาที` · hint ช่องกรอก: `เช่น 3F9A0C1B (8 ตัวอักษร)` — **เจ้าของโปรเจกต์รับรอง 2026-10-07** (#462, PR #470, 2026-09-27) | `devices_screen.dart:869` · `device_enrolment_dialog.dart:97` — เดิมบอก "6 หลัก" ไม่ตรงกับรหัสที่ server ออกจริง (8 ตัวอักษร hex ตัวใหญ่, `devices.service.ts` `createIn`) |
| ป้ายหน้า login หลังผูกเครื่อง ก่อน login ครั้งแรก | `ผูกเครื่องกับร้านแล้ว รอเข้าสู่ระบบเพื่อยืนยันสิทธิ์การใช้งาน` — **เจ้าของโปรเจกต์รับรอง 2026-10-07** (#465, PR #470, 2026-09-27) | `login_form.dart:188` — แสดงเฉพาะตอนยังไม่ login + มี device token + ยังไม่รู้ role (`hasUnconfirmedEnrolment`) · แทนป้าย `โหมด Backoffice (ยังไม่ได้ผูกเครื่อง POS)` ที่ไม่จริงหลังผูกแล้ว · เครื่อง backoffice ที่ login แล้วยังเห็นป้ายเดิม |
| device token ใช้ไม่ได้แล้ว (login ตอบ `DEVICE_RETIRED`/`DEVICE_TOKEN_INVALID`, #609) — **เจ้าของโปรเจกต์รับรอง 2026-10-07** | `เครื่องนี้ถูกปลดจากร้านแล้ว หรือไม่พบในระบบ จึงเปลี่ยนเป็นโหมด Backoffice — ผูกเครื่องใหม่ด้วยรหัสจากเจ้าของร้าน` | `AuthCubit.deviceEnrolmentGone` · ขึ้นใต้ฟอร์ม login · ป้ายกลับเป็น `โหมด Backoffice (ยังไม่ได้ผูกเครื่อง POS)` และลิงก์ `ผูกเครื่องขายหน้าร้าน (POS)` (เดิม `ผูกเครื่องขาย (POS Terminal)` จนถึง 2026-12-26) กลับมา · Drift/outbox ไม่ถูกแตะ — ผูกใหม่ยังถูกปฏิเสธด้วย `ENROL_UNSENT_WORK` ถ้ามีงานค้าง |
| หน้าจัดการเครื่อง เมื่อ session ไม่มีเครื่องที่ผูกแล้ว (#558) — **เจ้าของโปรเจกต์รับรอง 2026-10-07** | ไม่มี device token — หัวข้อ: `เบราว์เซอร์นี้ยังไม่ได้ผูกเครื่องกับร้าน`<br>คำอธิบาย: `การดูรายการเครื่องและออกรหัสผูกเครื่องต้องทำจากเครื่องที่ผูกกับร้านแล้ว ขอรหัสผูกเครื่องจากหน้า "จัดการเครื่อง" ของเครื่องที่ผูกไว้แล้ว แล้วกด "ผูกเครื่องนี้"`<br>`หากร้านไม่เหลือเครื่องที่ผูกไว้เลย (เช่น ล้างข้อมูลเบราว์เซอร์หรือเครื่องหาย) กรุณาติดต่อผู้ดูแลระบบเพื่อขอรหัสผูกเครื่องใหม่`<br>มี device token แต่ session ทำก่อนผูก (`403 DEVICE_ROLE_FORBIDDEN`): `เบราว์เซอร์นี้ผูกเครื่องแล้ว แต่การเข้าสู่ระบบครั้งนี้ทำก่อนผูกเครื่อง กรุณาออกจากระบบแล้วเข้าสู่ระบบใหม่` | `devices_screen.dart` `_NotEnrolledPanel` — แทนข้อความ `เครื่องนี้ขายของไม่ได้` + ปุ่มลองใหม่ที่ไม่มีทางสำเร็จ · ซ่อนปุ่ม `ออกรหัสผูกเครื่องใหม่` · ปุ่ม `ผูกเครื่องนี้`/`ออกจากระบบ` เป็นข้อความเดิม · "ผู้ดูแลระบบ" = platform admin ซึ่งใช้ `devices:replace` (#476) · ผูกเครื่องระหว่างล็อกอินอยู่ → ออกจากระบบให้อัตโนมัติ แล้วใช้ป้ายหลังผูกเครื่องด้านบน (ไม่มีข้อความใหม่) |
| เครื่องยังไม่ Seed เลขเอกสาร (Unseeded Counter) | `เครื่องยังไม่ได้เชื่อมต่อข้อมูลเลขเอกสาร กรุณาต่อเน็ตเพื่อเริ่มใช้งาน` | เตือนเมื่อเครื่อง pos ยังไม่เคยต่อเน็ตเพื่อดึงเลขเอกสารเริ่มต้น |
| เปิดที่เก็บ token ในเบราว์เซอร์ไม่ได้ (`TokenStoreUnavailableException`, ฝั่ง client) | `เปิดที่เก็บข้อมูลผูกเครื่องในเบราว์เซอร์ไม่ได้ กรุณารีโหลดหน้า — อย่าผูกเครื่องใหม่` — **ratified by owner 2026-09-25** (#400) | Flutter Web เปิด/เขียน IndexedDB (ที่เก็บ refresh + device token) ไม่ได้ · **ไม่มี fallback ไป localStorage** (ADR-0009) — `frontend/lib/data/storage/token_storage.dart` · ห้ามบอกว่า "ยังไม่ผูกเครื่อง" เพราะการผูกใหม่ได้ `device_no` ใหม่ (ADR-0004 F8) |
| เข้าสู่ระบบร้านอื่นไม่ได้ เพราะเครื่องยังมีงานของร้านเดิม (`TENANT_SWITCH_UNSENT_WORK`, ฝั่ง client) | `เครื่องนี้ยังมีงานของร้านเดิมค้างอยู่ (รายการค้างส่ง ชำระเครดิตค้างส่ง หรือบิลพัก) กรุณาเข้าสู่ระบบร้านเดิมเพื่อส่งหรือยกเลิกรายการให้เรียบร้อยก่อน จึงจะเข้าสู่ระบบร้านอื่นได้` — **เจ้าของโปรเจกต์รับรอง 2026-10-01** (ร่างที่รับรองมีคำว่า "หรือกะที่ยังไม่ปิด" และ "และปิดกะ" — agent ตัดออกเพราะกะที่เปิดอยู่ไม่บล็อกการเปลี่ยนร้านแล้ว · ข้อความที่ตัดแล้วเจ้าของยืนยัน 2026-10-01) | `frontend/lib/data/services/tenant_cache_guard.dart` — build API เท่านั้น: เก็บ tenant ของข้อมูลในเครื่องไว้ใน `app_meta.tenant_id` แล้วเทียบกับ `tid` ของ token ทุกครั้งที่เก็บ session (login + เปลี่ยนรหัสชั่วคราว) **ก่อน**เก็บ token · คนละร้าน → ล้าง cache ทั้งหมด (`AppDatabase.resetTenantCache`: ทุกตารางยกเว้น `app_meta`, รวม `sync_cursors` ให้ pull ใหม่จากศูนย์, `doc_counters`, PIN ออฟไลน์; ตั้งค่าร้านเหลือว่าง) ถ้าไม่มีงานค้าง; มี `outbox_ops` แถวใดก็ได้ / `pending_credit_payments` / `parked_sales` → ปฏิเสธ ไม่เก็บ session · ฐานเก่าไม่มี marker: login ผ่าน device token → เก็บประวัติของเครื่อง (ขาย คืน กะ ลิ้นชัก เลขเอกสาร outbox บิลพัก ซัพพลายเออร์) แต่ล้างส่วนที่ pull มาใหม่ได้ (`resetPulledCache`: สินค้า หมวด ลูกค้า ช่าง ใบเสนอราคา PO ตั้งค่า cursor — ถ้ายังมี `outbox_ops`/`pending_credit_payments` จะ**เก็บ**สินค้า ลูกค้า ช่างไว้ เพราะสต็อก/ยอดในเครื่องรวมผลของงานค้างแล้ว ล้างแค่ cursor ให้ pull เต็มรอบผ่าน stock guard ของ 08 §15), ไม่มี device token → ล้างทั้งหมดถ้าไม่มีงานค้าง ไม่งั้นปฏิเสธ · token ไม่มี `tid` → ปฏิเสธ (`TOKEN_TENANT_MISSING`) · ล้างแล้ว reply ของ pull ที่ค้างจาก session เดิมไม่เขียนอะไร (`cacheGeneration` + `writeCacheIfCurrent`) |
| ผูกเครื่องไม่ได้ เพราะเครื่องยังมีงานค้าง (`ENROL_UNSENT_WORK`, ฝั่ง client) — **เจ้าของโปรเจกต์รับรอง 2026-10-01** | `ผูกเครื่องใหม่ไม่ได้ เพราะเครื่องนี้ยังมีงานค้างอยู่ (รายการค้างส่ง ชำระเครดิตค้างส่ง หรือบิลพัก) กรุณาส่งหรือยกเลิกรายการให้เรียบร้อยก่อน` | `AuthRepository.enrolDevice` → `TenantCacheGuard.checkEnrolment` ตรวจ**ก่อน**ใช้รหัส (เจ้าของตัดสิน 2026-10-01): รหัสใหม่อาจเป็นของร้านอื่น แล้ว login จะถูกผูกกับร้านนั้น งานของร้านเดิมจะส่งหรือยกเลิกไม่ได้อีก · แสดงใน `device_enrolment_dialog.dart` แทน `รหัสผูกเครื่องไม่ถูกต้อง หรือหมดอายุแล้ว` |
| token ไม่มีรหัสร้าน (`TOKEN_TENANT_MISSING`, ฝั่ง client) — **เจ้าของโปรเจกต์รับรอง 2026-10-01** | `เข้าสู่ระบบไม่สำเร็จ ข้อมูลร้านจากระบบไม่ครบ กรุณาลองใหม่` | `TenantCacheGuard.admit` — server ใส่ `tid` ทุกครั้ง จึงไม่ควรเกิด · ปฏิเสธแทนการเดาว่าเป็นร้านเดิม |
| หน้าตั้งรหัสผ่านใหม่ (#443 PR3 — เจ้าของโปรเจกต์รับรอง 2026-10-07) | หัวข้อ: `ตั้งรหัสผ่านใหม่`<br>คำอธิบาย: `คุณเข้าสู่ระบบด้วยรหัสผ่านชั่วคราว กรุณาตั้งรหัสผ่านของคุณเองก่อนใช้งาน`<br>ช่อง: `รหัสผ่านใหม่` / `ยืนยันรหัสผ่านใหม่` · คำแนะนำ: `อย่างน้อย 12 ตัวอักษร เว้นวรรคหรือพิมพ์ภาษาไทยได้`<br>~~ไม่ตรงกัน: `รหัสผ่านทั้งสองช่องไม่ตรงกัน`~~ (เลิกใช้ 2026-10-01 — แทนด้วยรายการตรวจด้านล่าง ปุ่มบันทึกกดไม่ได้จนผ่านครบ)<br>ปุ่ม: `บันทึกรหัสผ่าน` / `ยกเลิก`<br>token หมดอายุ/ใช้แล้ว: `หมดเวลาเปลี่ยนรหัสผ่าน กรุณาเข้าสู่ระบบใหม่ด้วยรหัสผ่านชั่วคราว` | `frontend/lib/presentation/widgets/change_password_form.dart` — แทนที่ฟอร์ม login ตอน `AuthPasswordChangeRequired` (ไม่มี route ใหม่) |
| แถบแจ้งรหัสผ่านถูกเปลี่ยน (#443 PR3 — เจ้าของโปรเจกต์รับรอง 2026-10-07) | `รหัสผ่านถูกเปลี่ยนเมื่อ {วันเวลา} ถ้าไม่ใช่คุณ กรุณาติดต่อทีมงานทันที` · ปุ่ม `รับทราบ` | แสดงใน `AppShell` เมื่อ `passwordChangedAt` จาก login อยู่ในช่วง **7 วัน** (agent เลือก — owner ยังไม่ตัดสิน) · `password_changed_banner.dart` |
| ตั้ง PIN ออฟไลน์ด้วยรหัสชั่วคราว (#443 PR3 — เจ้าของโปรเจกต์รับรอง 2026-10-07) | `ต้องเปลี่ยนรหัสผ่านชั่วคราวก่อน จึงจะตั้งรหัส PIN ได้` | `OfflinePinRepository.setPin` — token จำกัดสิทธิ์ต้องไม่ใช้ตั้ง PIN และไม่นับเป็น `iat` ของหน้าต่าง 3 วัน (v2 ข้อ 4) |
| ปุ่มแสดง/ซ่อนรหัสผ่าน (รูปตา) ทุกช่องรหัสผ่าน — **เจ้าของโปรเจกต์รับรอง 2026-10-01** (feedback เจ้าของร้าน, #529) | tooltip ช่องรหัสผ่าน: `แสดงรหัสผ่าน` / `ซ่อนรหัสผ่าน` · ช่อง PIN: `แสดงรหัส PIN` / `ซ่อนรหัส PIN` | `frontend/lib/presentation/widgets/password_field.dart` `PasswordField` — ทุกช่องที่ได้ปุ่มตา: `login_form.dart` ช่องรหัสผ่าน + ช่อง PIN ออฟไลน์ · `offline_pin_setup_dialog.dart` ช่องรหัสผ่านบัญชีร้านปัจจุบัน + ช่อง PIN ใหม่ + ช่องยืนยัน PIN · `change_password_form.dart` ช่องรหัสผ่านใหม่ + ยืนยัน (ผ่าน `AppTextField(obscureText: true)` ยกเว้นตัวหลัง) · `server/docker/platform-ui/html` ช่องรหัสผ่าน login ใช้คำเดียวกัน · ปุ่มตากดไม่ได้เมื่อช่องถูกปิดใช้งาน |
| รายการตรวจรหัสผ่านใหม่ (ติ๊กสด) — **เจ้าของโปรเจกต์รับรอง 2026-10-01** (feedback เจ้าของร้าน, #529) | `อย่างน้อย 12 ตัวอักษร` · `ไม่เกิน 128 ตัวอักษร` · `รหัสผ่านทั้งสองช่องตรงกัน`<br>หมายเหตุใต้รายการ: `เมื่อกดบันทึก ระบบจะตรวจด้วยว่าไม่ใช่รหัสผ่านที่เดาง่าย และไม่ซ้ำรหัสผ่านชั่วคราว` | `password_field.dart` `PasswordRequirements` — ติ๊กเฉพาะกฎที่ server บังคับจริง (`server/src/common/password.ts` `passwordPolicyViolation` + `MAX_PASSWORD_LENGTH`) · blocklist / ไม่ซ้ำรหัสชั่วคราว ตรวจได้ที่ server เท่านั้นจึงเป็นหมายเหตุ ไม่ใช่ติ๊ก · ไม่มีมาตรวัดความแข็งแรง (server ไม่มีกฎนี้) · ช่องว่างยังไม่ติ๊กข้อใดเลย (รวมข้อ 128) · ข้อความ `WEAK_PASSWORD` `common` แก้พร้อมกัน (§8.1) — **เจ้าของโปรเจกต์รับรอง 2026-10-01** |
| ล้างรายการสินค้าทั้งตะกร้า (หน้าขายสินค้า, เมนู ⋯ ของบิล — เดิมเป็นปุ่มที่หัวข้อ `รายการสินค้า (N)` ย้ายใน #858) — **เจ้าของโปรเจกต์รับรอง 2026-10-01** (#532) | รายการในเมนู ⋯: `ล้างรายการ` (แสดงเมื่อมีสินค้า ≥ 1)<br>กล่องยืนยัน: หัวข้อ `ล้างรายการสินค้าทั้งหมด?` · เนื้อหา `จะลบสินค้าทั้ง N รายการออกจากตะกร้า ย้อนกลับไม่ได้` · ปุ่ม `ยกเลิก` (โฟกัสเริ่มต้น) / `ล้างรายการ` (สีแดง) | `checkout_screen.dart` `_confirmClearCart` — ถามยืนยันเสมอ; รีเซ็ตเหมือนหลังขาย/พักบิล (ลูกค้า ช่าง ส่วนลด วิธีจ่าย เงินรับ); ไม่แตะ `PendingWrites` |
| ลบสินค้าหลายรายการ (หน้าสินค้า/สต็อก) — **เจ้าของโปรเจกต์รับรอง 2026-10-01** (คำขอเจ้าของร้าน, #531) | ปุ่มเข้า/ออกโหมด: `เลือกเพื่อลบ` / `ยกเลิกการเลือก`<br>แถบล่าง: `เลือกแล้ว {N} รายการ` · `(ไม่อยู่ในตัวกรอง {M})` · `เลือกทั้งหมด (ที่กรองอยู่ {K})` / `ไม่เลือกทั้งหมด (ที่กรองอยู่)` · `ล้างที่เลือก` · `ลบที่เลือก ({N})` · `กำลังลบ…`<br>ยืนยัน: หัวข้อ `ลบสินค้า {N} รายการ` (ไม่มีรายการที่ลบได้: `ลบสินค้าไม่ได้`) · `การลบจะไม่สามารถกู้คืนได้` (ข้อความเดิมของลบทีละชิ้น) · `มี {K} รายการที่ยังมีสต็อกคงเหลือ รวม {S} ชิ้น — สต็อกนี้จะหายจากคลังด้วย` · `ลบไม่ได้ {B} รายการ: …` · ป้ายแถว `คงเหลือ {n}` / `ลบไม่ได้` · ช่อง `พิมพ์ {N} เพื่อยืนยัน` · ปุ่ม `ยกเลิก` / `ลบ {N} รายการ` (ไม่มีรายการที่ลบได้: ปุ่มเดียว `ปิด`)<br>เหตุผลลบไม่ได้: `มีรายการขาย/คืนที่ยังไม่ได้ส่งขึ้นเซิร์ฟเวอร์ — ซิงก์ให้เสร็จก่อนลบ`<br>ผล: `ลบแล้ว {X} รายการ` · หัวข้อ `ผลการลบสินค้า` · `ไม่สำเร็จ {Y} รายการ (รายการที่ยังอยู่ในคลังยังเลือกค้างไว้)` · ต่อท้ายเหตุผลของรายการที่หายไปหลังโหลดใหม่: `ไม่พบสินค้านี้แล้ว (อาจถูกลบไปแล้ว)` · ปุ่ม `ปิด` · ล้มเหลวแบบไม่มีข้อความจาก server: `ลบไม่สำเร็จ กรุณาลองใหม่` | `products_screen.dart` (`_bulkBar`, `_BulkDeleteDialog`) · `products_repository.dart` (`deleteMany`, `productHasUnsyncedOps`, `productDeleteFailed`) · ต้องพิมพ์จำนวนเมื่อเลือก > 5 รายการ (นับทุกรายการที่เลือก รวมที่ลบไม่ได้) **หรือ** มีรายการที่จะลบยังมีสต็อก (เจ้าของโปรเจกต์ตัดสิน 2026-10-01: คงทั้งสองเงื่อนไข) · ใช้ได้ทุกเครื่องรวมเครื่องขาย `pos` (ทุกบัญชีเป็น `owner` — เจ้าของโปรเจกต์ตัดสิน 2026-10-01, ไม่มี gate) · ลบทีละชิ้น (ปุ่มถังขยะในแถว) ใช้ guard + ข้อความเดียวกันผ่าน `deleteMany([id])` — ล้มเหลวขึ้นเป็น SnackBar · ใช้ `DELETE /products/:id` เดิม (soft delete) ทีละรายการ key ละตัว · โหมดออฟไลน์ (Degraded) ใช้ข้อความเดิม `ระบบอยู่ในสถานะออฟไลน์ ไม่สามารถดำเนินการเกี่ยวกับสินค้าได้` |
| ลบสินค้าหลายรายการ — เตือนสินค้าที่อยู่ในเอกสารที่ยังเปิด — **เจ้าของโปรเจกต์รับรอง 2026-10-01** (เจ้าของโปรเจกต์ตัดสินให้เตือนแต่ยังลบได้) | กล่องเตือน: `มี {K} รายการที่อยู่ในใบสั่งซื้อที่ยังไม่รับของ ใบเสนอราคาที่ยังไม่หมดอายุ หรือบิลที่พักในเครื่องนี้ — ยังลบได้ แต่เอกสารเหล่านั้นจะอ้างถึงสินค้าที่ถูกลบ`<br>ต่อท้ายแถว: `อยู่ใน: ` + รายการคั่นด้วย `, ` จาก `ใบสั่งซื้อ {poNo}` · `ใบเสนอราคา {quoteNo}` · `บิลที่พัก {วันเวลา}` | `products_repository.dart` `openDocumentRefs` (อ่าน Drift ในเครื่องอย่างเดียว ตารางละหนึ่ง query ไม่มี `IN` list) · ใบสั่งซื้อ = `status = 'open'` จับคู่ด้วย partNo ไม่สนตัวพิมพ์ (บรรทัด PO ไม่มี productId — แบบเดียวกับ `receivePO`) · ใบเสนอราคา = ไม่ `converted` และยังไม่หมดอายุ (`QuoteRowStatus`) · บิลที่พัก = `parked_sales` ของเครื่องนี้ · บน API build ใบสั่งซื้อ/ใบเสนอราคาคือสำเนาที่ดึงลง Drift ล่าสุด · **ไม่**ทำให้ต้องพิมพ์ยืนยันเพิ่ม และไม่กันการลบ · ลบทีละชิ้นไม่ได้เตือนนี้ |
| server ปฏิเสธข้อมูลที่ส่งไป แบบไม่มี code เฉพาะ (`400 BAD_REQUEST` จาก `BadRequestException` ธรรมดา) — **เจ้าของโปรเจกต์รับรอง 2026-10-07** (2026-10-03) | `ข้อมูลไม่ถูกต้อง กรุณาตรวจสอบแล้วลองใหม่` | `server_error_resolver.dart` `BAD_REQUEST` — เดิมแสดง `message` อังกฤษของ server ตรง ๆ (เช่น `name is required`) · `message` ที่ขึ้นต้นด้วยภาษาไทย (เช่น `INVALID_BACKUP` ด้านบน) ยังชนะเหมือนเดิม · ที่มา: เพิ่มช่างบน mob04 ได้ 400 แล้วปุ่มหมุนค้าง (`fix/add-mechanic-400-hang`) |
| หน้าตั้งค่า → สำรอง/กู้คืน → กู้คืนข้อมูล บน API build (`USE_API_WRITES`) — **เจ้าของโปรเจกต์รับรอง 2026-10-07** (2026-10-03) | `ระบบนี้เก็บข้อมูลบนเซิร์ฟเวอร์ ไม่สามารถกู้คืนข้อมูลจากไฟล์ในหน้านี้ได้ — การนำเข้าข้อมูลเข้าระบบ ให้ผู้ดูแลแพลตฟอร์มเป็นผู้ดำเนินการ` | ~~แทนที่ปุ่ม/ช่องเลือกไฟล์ทั้งหมด (owner ตัดสิน 2026-10-03 ทางเลือก A)~~ *(2026-10-07: หน้าจอไม่แสดงแล้ว — ปุ่มกู้คืนส่งไฟล์ไป `POST /backup/import` แทน ดูแถวถัดไป)* · `SnapshotRepository.importLegacyBackup` ยังโยน `PosException('IMPORT_BLOCKED_API_BUILD')` ด้วยข้อความนี้ (API build ห้ามกู้คืนลง Drift อย่างเดียว) · build ออฟไลน์ (Drift-only) กู้คืนได้ตามเดิม · ดาวน์โหลด backup ใช้ได้ทั้งสอง build |
| หน้าตั้งค่า → สำรอง/กู้คืน → กู้คืนข้อมูล บน API build — เจ้าของร้านแทนที่ข้อมูลทั้งร้านจากไฟล์ (`POST /backup/import?mode=replace`, 2026-10-07) — **agent ร่าง** | กล่องเตือน: `การนำเข้าจะแทนที่ข้อมูลทั้งหมดของร้านบนเซิร์ฟเวอร์ (สินค้า ลูกค้า ช่าง บิล กะ ฯลฯ) ด้วยข้อมูลในไฟล์ — ระบบเก็บสำเนาข้อมูลเดิมไว้บนเซิร์ฟเวอร์ก่อนแทนที่ · ต้องเป็นไฟล์ที่ส่งออกจากระบบนี้เท่านั้น`<br>ยืนยัน: `ยืนยันการแทนที่ข้อมูลทั้งร้าน? พิมพ์ชื่อร้าน "{ชื่อร้าน}" เพื่อยืนยัน` + ช่อง `ชื่อร้าน` (ปุ่ม `ยืนยัน` กดได้เมื่อพิมพ์ตรง)<br>ระหว่างรอ: `กำลังนำเข้าข้อมูล… กรุณาอย่าปิดหน้านี้`<br>สำเร็จ: `นำเข้าข้อมูลสำเร็จ — เครื่องนี้แสดงข้อมูลใหม่แล้ว · เครื่องอื่นของร้านยังมีข้อมูลเดิมค้างอยู่ในเครื่อง ให้ใช้เครื่องนี้ทำงานต่อ` (การดึงข้อมูลนำแถวใหม่/ที่แก้มาได้ แต่ไม่ลบแถวที่การแทนที่ลบบน server — เครื่องอื่นจึงค้างข้อมูลเดิม; ยังไม่มีทางล้างในแอป) · ถ้าดึงข้อมูลใหม่ลงเครื่องนี้ไม่สำเร็จ: `นำเข้าข้อมูลสำเร็จ — กรุณารีเฟรชหน้านี้และเครื่องอื่นของร้านเพื่อโหลดข้อมูลใหม่`<br>ปฏิเสธ (ขึ้นต้นด้วย `เกิดข้อผิดพลาด: ` เดิม): เครื่องมีงานค้าง → `นำเข้าข้อมูลไม่ได้ เพราะเครื่องนี้ยังมีงานค้างอยู่ (รายการค้างส่ง ชำระเครดิตค้างส่ง หรือบิลพัก) กรุณาส่งหรือยกเลิกรายการให้เรียบร้อยก่อน` · `409 TENANT_NOT_EMPTY` → `นำเข้าไม่ได้ — ร้านนี้มีข้อมูลการขายหรือเอกสารแล้ว` · `409 IMPORT_IN_PROGRESS` → `มีการนำเข้าข้อมูลที่ยังทำไม่เสร็จ กรุณารอสักครู่แล้วลองใหม่` · `400 CONFIRM_SHOP_NAME_MISMATCH` → `ชื่อร้านที่พิมพ์ไม่ตรงกับชื่อร้านในระบบ — ยังไม่ได้นำเข้าข้อมูล` · `400 INVALID_ID` → `ไฟล์นี้ไม่ได้ส่งออกจากระบบนี้ (ไฟล์จากโปรแกรมเดิม) — นำเข้าไม่ได้` · `400` อื่น → `ไฟล์นี้นำเข้าไม่ได้ — ข้อมูลในไฟล์ไม่ผ่านการตรวจสอบ` · `413` → `ไฟล์ใหญ่เกินไป (เกิน 10 MB) — นำเข้าไม่ได้` · `403 DEVICE_ROLE_FORBIDDEN` → `ต้องใช้เครื่องที่ลงทะเบียนแล้วจึงจะนำเข้าข้อมูลได้` · งานล้ม → `นำเข้าข้อมูลไม่สำเร็จ ข้อมูลเดิมของร้านยังอยู่ครบ` · คำตอบหาย/5xx แล้วไม่พบงาน → `ไม่ได้รับคำตอบจากระบบ — ยังไม่ทราบว่าระบบได้รับไฟล์หรือไม่ เครื่องนี้จะตรวจผลอีกครั้งเมื่อเปิดแอปหรือเข้าสู่ระบบครั้งถัดไป กรุณาอย่าส่งไฟล์ซ้ำทันที` · รอเกิน 3 นาที → `การนำเข้ายังไม่เสร็จ — เครื่องนี้จะตรวจผลอีกครั้งเมื่อเปิดแอปหรือเข้าสู่ระบบครั้งถัดไป` | `settings_screen.dart` `_BackupTab` + `owner_import_repository.dart` · ไม่แสดงข้อความอังกฤษจาก server เลย (รายละเอียดอยู่ใน log/`import_jobs.error`) · สำเร็จแล้วเครื่องนี้ล้างข้อมูลเดิมในเครื่อง (`AppDatabase.resetAfterServerImport` — เก็บ PIN ออฟไลน์ ตัวนับเลขเอกสาร และป้ายร้าน) ดึงสินค้า/ลูกค้า/ช่าง/ตั้งค่าใหม่ คัดบิล+ใบลดหนี้ของร้านลงเครื่องครั้งเดียว (`GET /sales`, `GET /returns`) และอ่านตัวนับเลขเอกสารจาก server ใหม่ · ถ้าแอปถูกปิด/เน็ตหลุดก่อนทำส่วนนี้เสร็จ app_meta `pending_server_import` (jobId) ทำให้ทำต่อเมื่อเปิดแอป/เข้าสู่ระบบครั้งถัดไป (`resumePendingImport`) · ยังว่างในแอปหลังนำเข้า (อ่าน Drift อย่างเดียว ไม่มีการดึง): ประวัติกะ+รายการเงินลิ้นชัก, ความเคลื่อนไหวสต็อก, ผู้จำหน่าย (ราคาทุนตามผู้จำหน่าย), ประวัติชำระเครดิตช่าง, บิลพักจากไฟล์ · ไฟล์ JSON เสีย ตรวจในเครื่องก่อนส่ง (`backup_file.dart` ข้อความเดิม) · ออฟไลน์ใช้ข้อความเดิม `ระบบอยู่ในสถานะออฟไลน์ ไม่สามารถกู้คืนข้อมูลได้` |
| เซสชันนี้ไม่ใช่เครื่องขาย `pos` (ไม่มี device token เช่นหลังล้างข้อมูลเว็บ หรือเป็นเครื่อง `backoffice`) บนหน้าขายสินค้าและหน้าลิ้นชักเงินสด (#476) — **เจ้าของโปรเจกต์รับรองแล้ว 2026-10-03** (PR #567) | `เครื่องนี้ยังไม่ได้ลงทะเบียนเป็นเครื่องขาย (POS) — ลงทะเบียนเครื่องที่หน้าจัดการเครื่อง` · ปุ่ม `ไปหน้าจัดการเครื่อง` (ไป `/devices`) | `device_role_banner.dart` — แถบค้างบนสุดของทั้งสองหน้าเมื่อ `drole` ของ refresh token ไม่ใช่ `pos` · กดชำระเงิน/เปิดกะจะขึ้นข้อความนี้ **ก่อน** `กรุณาเปิดกะก่อนขาย` · `403 DEVICE_ROLE_FORBIDDEN` จาก server บนการขาย/เปิด-ปิดกะ/รายการเงินแสดงข้อความนี้แทน `เครื่องนี้ขายของไม่ได้` (ข้อความ §8 เดิมยังใช้ที่อื่น) · ใช้ `เครื่องนี้` ไม่ใช่ `เบราว์เซอร์นี้` เพราะ APK Android ก็ขึ้นข้อความเดียวกัน · ไม่แสดงบน build ออฟไลน์ (ไม่มีการเข้าสู่ระบบ) |
| ส่วนลดท้ายบิลแบบ ฿ / % (หน้าขายสินค้า, ปุ่มสลับข้างช่อง `ส่วนลด`) — **เจ้าของโปรเจกต์รับรอง 2026-10-04** (คำขอเจ้าของร้าน, #594) | tooltip ปุ่ม `฿`: `ส่วนลดเป็นบาท` · tooltip ปุ่ม `%`: `ส่วนลดเป็นเปอร์เซ็นต์` | เป็นแค่ UI — บิลยังเก็บส่วนลดเป็นบาท = `round2(ยอดรวม × % / 100)` คำนวณใหม่เมื่อตะกร้าเปลี่ยน; พักบิล/บันทึกใบเสนอราคาเก็บเป็นบาท เรียกคืนแล้วกลับเป็นโหมด ฿ (ไม่ตามยอดอีก); โหมด % แสดง `= ฿…` ข้างคำว่า `ส่วนลด` (ไม่มีคำไทย) · `checkout_bill_pane.dart` |
| หน้าตั้งค่า → แท็บ `บัญชีรับเงิน QR` (บัญชีรับเงิน QR, คำขอเจ้าของร้าน 2026-10-10) — **เจ้าของโปรเจกต์รับรอง 2026-10-10** | หัวข้อ: `บัญชีรับเงิน QR` · นับ: `บัญชีรับเงิน {n}/5` · ปุ่ม: `+ เพิ่มบัญชี` (กดไม่ได้เมื่อครบ 5) · ว่าง: `ยังไม่มีบัญชีรับเงิน QR` · แถว: `พร้อมเพย์ {หมายเลข}` / `รูป QR`, ป้าย `ค่าเริ่มต้น`, ปุ่ม `ตั้งเป็นค่าเริ่มต้น` / `แก้ไข` / `ลบ` · ไม่ใช่เจ้าของร้าน (อ่านอย่างเดียว): `เฉพาะเจ้าของร้านเท่านั้นที่แก้ไขบัญชีรับเงินได้` · ยืนยันลบ: `ลบบัญชีรับเงิน?` / `ลบ "{ชื่อเล่น}" ออกจากรายการ บิลเก่าที่รับเงินเข้าบัญชีนี้ยังแสดงในรายงานเป็น "บัญชีที่ลบแล้ว"` (ปุ่ม `ลบ`) | `payment_accounts_settings.dart` · ชื่อธนาคาร = ตารางรหัสธนาคาร 16 แถวในสัญญา (`paymentAccountBanks`) · ไม่มีโลโก้ธนาคาร |
| หน้าตั้งค่า → dialog เพิ่ม/แก้บัญชีรับเงิน — **เจ้าของโปรเจกต์รับรอง 2026-10-10** | หัวข้อ: `เพิ่มบัญชีรับเงิน` / `แก้ไขบัญชีรับเงิน` · ช่อง: `ชื่อเล่น` (hint `เช่น บัญชีร้าน`), `ธนาคาร`, `ชนิด` = `พร้อมเพย์` / `รูป QR`, `หมายเลขพร้อมเพย์` (hint `เบอร์มือถือ 10 หลัก / เลขประจำตัว 13 หลัก / e-Wallet 15 หลัก`), ปุ่ม `เลือกรูป QR` / `เปลี่ยนรูป QR`, สวิตช์ `ตั้งเป็นค่าเริ่มต้น` · แก้บัญชีเดิม: `เปลี่ยนชนิดไม่ได้ — ถ้าต้องการ ให้ลบแล้วเพิ่มใหม่` · ปุ่ม `ยกเลิก` / `บันทึก` | `payment_accounts_settings.dart` |
| ตรวจข้อมูลบัญชีรับเงิน (dialog ก่อนส่ง และ Drift build) — **เจ้าของโปรเจกต์รับรอง 2026-10-10** | `กรุณากรอกชื่อเล่นบัญชี (ไม่เกิน 40 ตัวอักษร)` · `กรุณาเลือกธนาคาร` · `หมายเลขพร้อมเพย์ต้องเป็นเบอร์มือถือ 10 หลัก เลขประจำตัว 13 หลัก หรือ e-Wallet 15 หลัก` · `กรุณาเลือกรูป QR` · `รูป QR ใหญ่เกิน 300 KB กรุณาเลือกรูปอื่น` · `ชนิดบัญชีไม่ถูกต้อง` · อ่านไฟล์รูปไม่ได้: `อ่านรูปไม่ได้ กรุณาเลือกไฟล์รูป PNG หรือ JPG` · Drift build ครบ 5: `บันทึกบัญชีรับเงินได้สูงสุด 5 บัญชี` | `payment_accounts_repository.dart` `paymentAccountError` · `qr_image.dart` |
| บันทึกบัญชีรับเงินตอนออฟไลน์ (API build, Degraded) — **เจ้าของโปรเจกต์รับรอง 2026-10-10** | `ระบบอยู่ในสถานะออฟไลน์ ไม่สามารถบันทึกบัญชีรับเงินได้` | `ApiPaymentAccountsRepository` — เขียนออนไลน์เท่านั้นเหมือน `PATCH /settings` |
| แก้/ลบบัญชีที่ถูกลบไปแล้ว (`404 NOT_FOUND` บน `/payment-accounts/:id`) — **เจ้าของโปรเจกต์รับรอง 2026-10-10** | `ไม่พบบัญชีรับเงินนี้ อาจถูกลบไปแล้ว` | `ApiPaymentAccountsRepository` — เฉพาะ route นี้ (`NOT_FOUND` ทั่วไปไม่เปลี่ยน) · 5xx บน route นี้ = ข้อความเชื่อมต่อ ไม่แสดงข้อความจาก server |
| หน้าขายสินค้า → วิธีชำระ `โอน/QR` — **เจ้าของโปรเจกต์รับรอง 2026-10-10** | ปุ่ม `ขยาย` (QR เต็มจอ, ปุ่มปิด tooltip `ปิด`) · `เปลี่ยนบัญชี` (ชิปเลือกบัญชี) · ยังไม่มีบัญชี: `ยังไม่มีบัญชีรับเงิน QR — เจ้าของร้านเพิ่มได้ที่ ตั้งค่า → บัญชีรับเงิน QR` · แสดง QR ไม่ได้: `แสดง QR ของบัญชีนี้ไม่ได้ กรุณาแก้ไขบัญชีในตั้งค่า` | `qr_payment_panel.dart` · ไม่มีขั้นยืนยันรับเงิน (เจ้าของร้านตัดสิน) · บัญชีที่บิลบันทึกถูก pin ไว้เมื่อเลือกครั้งแรก |
| รายงานปิดกะ → ใต้ยอด `โอน/QR` แยกตามบัญชี — **เจ้าของโปรเจกต์รับรอง 2026-10-10** | แถว `· {ชื่อเล่น} ({n} บิล)` · บัญชีที่ไม่อยู่ในเครื่องแล้ว: `บัญชีที่ลบแล้ว` · บิลไม่ระบุบัญชี: `ไม่ระบุบัญชี` | `closing_report.dart` |
| หน้าขายสินค้า → การ์ดสินค้าแบบมีรูป (รูปสินค้า, คำขอเจ้าของร้าน 2026-10-10) — **agent ร่าง รอเจ้าของรับรอง** | สถานะสต็อกบนการ์ด: `มีสินค้า` (คู่กับ `สต็อกต่ำ` / `หมด` เดิม) · tooltip ปุ่มแว่นขยายมุมขวาล่างของรูป: `ดูรูป` · ปุ่มในหน้าต่างรูปใหญ่: `ปิด` (ชื่อและรหัสสินค้าแสดงใต้รูป) | ปุ่ม `ดูรูป` ไม่เพิ่มสินค้าลงตะกร้า · ไม่มีรูป / โหลดไม่ได้ = ไอคอนแทน ไม่มีข้อความ error |
| หน้าสินค้า/สต็อก → แก้ไขสินค้า → ส่วน `รูปสินค้า` (เจ้าของร้านเท่านั้น, ออนไลน์เท่านั้น) — **agent ร่าง รอเจ้าของรับรอง** | หัวข้อ: `รูปสินค้า` · ปุ่ม: `เลือกรูป` / `เปลี่ยนรูป` (เมื่อมีรูปแล้ว) / `ลบรูป` · ยืนยันลบ: หัวข้อ `ลบรูปสินค้า?`, เนื้อหา `ลบรูปของ "{ชื่อสินค้า}" ออก การ์ดสินค้าจะแสดงเป็นไอคอนแทน`, ปุ่ม `ลบ` · ออฟไลน์: `ต้องเชื่อมต่ออินเทอร์เน็ตจึงจะเปลี่ยนรูปสินค้าได้` · ไม่ใช่เจ้าของ: `เฉพาะเจ้าของร้านเท่านั้นที่เปลี่ยนรูปสินค้าได้` (ฝั่ง client; ข้อความของ server `OWNER_ONLY` ที่ `PUT`/`DELETE …/image` อยู่ที่ตาราง §8.1) | หน้าต่าง `เพิ่มสินค้าใหม่` ไม่มีส่วนนี้ · Drift build ไม่มีส่วนนี้ · ข้อผิดพลาดของ server: `PRODUCT_IMAGE_INVALID` / `PRODUCT_IMAGE_TOO_LARGE` (§8.1) |
| หน้าตั้งค่า → สำรอง/กู้คืน บน API build — ไฟล์ `.zip` พร้อมรูปสินค้า (2026-10-10) — **agent ร่าง รอเจ้าของรับรอง** | ปุ่มสำรอง: `ดาวน์โหลดไฟล์ backup (.zip)` · ระหว่างเตรียมไฟล์: `กำลังเตรียมไฟล์สำรอง (ข้อมูลและรูปสินค้า)… กรุณาอย่าปิดหน้านี้` · คำใบ้ช่องเลือกไฟล์: `รองรับไฟล์ .zip หรือ .json ที่ส่งออกจากระบบนี้เท่านั้น` · บรรทัดไฟล์ที่เลือก: `ไฟล์: {ชื่อ} ({n} MB) · ข้อมูลและรูปสินค้า` · เกินเพดาน: `ไฟล์ใหญ่เกินไป (เกิน 200 MB) — นำเข้าไม่ได้` · ส่งออก: `ต้องใช้เครื่องที่ลงทะเบียนแล้วจึงจะส่งออกข้อมูลได้` / `สร้างไฟล์สำรองไม่สำเร็จ กรุณาลองใหม่` / `การเตรียมไฟล์สำรองใช้เวลานานเกินไป กรุณาลองใหม่อีกครั้ง` | ข้อความ import อื่น ๆ (แถวกู้คืนข้อมูลด้านบน) ไม่เปลี่ยน · Drift build ยังเป็น `ดาวน์โหลดไฟล์ backup (.json)` |
| หน้าสั่งซื้อ → ปุ่มพิมพ์ใบสั่งซื้อ A4 (คำขอเจ้าของร้าน 2026-10-22, PR #747) — **agent ร่าง รอเจ้าของรับรอง** | ปุ่มบนการ์ดใบสั่งซื้อ: `พิมพ์` · หัวกระดาษ: `ใบสั่งซื้อ` / `PURCHASE ORDER` · `ผู้ขาย · SUPPLIER` · `เลขที่` · `วันที่` · หัวตาราง: `#` / `รหัสสินค้า` / `รายการ` / `จำนวน` · ท้ายตาราง: `รวม {n} รายการ · {m} ชิ้น` · ช่องลงชื่อ: `ผู้สั่งซื้อ · ORDERED BY` | 🔴 กระดาษส่งให้เซลล์ของซัพพลายเออร์: **ไม่มีราคา/ต้นทุน/ยอดรวมเงิน และไม่มีสถานะภายใน** (เจ้าของโปรเจกต์ 2026-10-22) · ใบที่ `ยกเลิก` ไม่มีปุ่มพิมพ์ · อ่านข้อมูลในเครื่องเท่านั้น ใช้ได้ทั้ง Drift build และ API build |
| หน้าสินค้า/สต็อก → ตรวจนับสต็อก (pain-points 2026-10-23 §6.2 ข้อ 2) — **agent ร่าง รอเจ้าของรับรอง** | ปุ่มแท็บสต็อก: `ตรวจนับสต็อก` · หัวหน้า: `ตรวจนับสต็อก` / `ตรวจทานก่อนปรับสต็อก` · แถวสินค้า: `ในระบบ {n}` · ช่องกรอก: `นับได้` · แถบล่าง: `นับแล้ว {n} รายการ · ไม่ตรง {m} รายการ` · ปุ่ม `ตรวจทาน ({m})` · สรุป: `ไม่ตรง {m} รายการ · เพิ่ม {a} ชิ้น · ลด {b} ชิ้น` · แถวตรวจทาน: `{รหัส} · ในระบบ {n} → นับได้ {c}` · ช่อง `หมายเหตุเพิ่มเติม (ไม่บังคับ)` · `บันทึกการปรับว่า "{หมายเหตุ}"` · หมายเหตุที่บันทึกใน movement: `ตรวจนับ {วันที่} #{รหัสรอบ 6 ตัว}` (+ ` · {หมายเหตุเพิ่มเติม}`) · กดยืนยันครั้งแรกแล้วดึงยอดล่าสุดไม่ได้: `ดึงยอดสต็อกล่าสุดไม่สำเร็จ ยังไม่ได้ปรับสต็อก — {ข้อความ error}` · ยอดในระบบเปลี่ยนก่อนยืนยัน: `ยอดในระบบเปลี่ยนไประหว่างนับ — ตรวจทานตัวเลขใหม่แล้วกดยืนยันอีกครั้ง` · โหลดสินค้าไม่สำเร็จ: ปุ่ม `ลองใหม่อีกครั้ง` (คำที่รับรองแล้ว) · ปุ่ม `กลับไปแก้` / `ยืนยันปรับสต็อก` / `ลองอีกครั้ง` · ระหว่างปรับ: `กำลังปรับสต็อก {i}/{m}…` · ล้มเหลว: `ปรับสต็อกไม่ครบ — ปรับแล้ว {n} รายการ · ยังไม่ได้ปรับ {m} รายการ`, `ไม่สำเร็จที่ {ชื่อ}: {ข้อความ error}`, `ปรับแล้ว:`, `{ชื่อ} ({รหัส}) → {c}` · สินค้าถูกลบระหว่างนับ: `ไม่พบสินค้านี้แล้ว` · ออกกลางคัน: หัวข้อ `ออกจากหน้าตรวจนับ?`, `จำนวนที่นับไว้ {n} รายการจะหายไป`, ปุ่ม `ออก` · สำเร็จ (snackbar): `ปรับสต็อกตามที่นับแล้ว {n} รายการ` | ไม่มีเส้นทางเขียนใหม่: ปรับทีละรายการผ่าน `adjustStock` เดิม (`adjustment-in`/`adjustment-out`) · สินค้าที่ไม่ได้กรอกไม่นับ (ไม่ใช่ 0) · ส่วนต่างถูกล็อกตอนกดยืนยันครั้งแรก (ลองอีกครั้งส่งค่าเดิม คีย์เดิม — server ตอบซ้ำ ไม่ปรับซ้ำ) และแก้จำนวนไม่ได้อีก · ออฟไลน์ (Degraded) ใช้ข้อความเดิม `ระบบอยู่ในสถานะออฟไลน์ ไม่สามารถดำเนินการเกี่ยวกับสินค้าได้` · จำนวนที่นับอยู่ในหน่วยความจำเท่านั้น ไม่ลง Drift |
| หน้าลิ้นชักเงินสด → หมวดเงินออก + รายงาน `เงินสดออกไปไหน` (คำขอเจ้าของร้าน 2026-10-23, `docs/research/pain-points-ai-leverage-2026-10-23.md` §6.2 ข้อ 1) — **agent ร่าง รอเจ้าของรับรอง** | ปุ่มหมวดใต้ช่องหมายเหตุ (เฉพาะ `เงินออก`): `ค่าน้ำ` · `ค่าไฟ` · `ค่าแรง` · `จ่ายซัพ` · `อื่นๆ` → เขียนหมายเหตุเป็น `ค่าไฟ` หรือ `ค่าไฟ: <ข้อความ>` · ปุ่มหัวหน้าจอ: `เงินสดออกไปไหน` · หัวข้อ popup: `เงินสดออกไปไหน` · tooltip: `เดือนก่อน` / `เดือนถัดไป` / `ปิด` · กลุ่ม: ชื่อหมวด 4 ตัวแรก + `อื่นๆ/ไม่ระบุ` (ปุ่ม `อื่นๆ` และหมายเหตุที่ไม่ได้ขึ้นต้นด้วยหมวด) + `ไม่มีหมายเหตุ` · แถว: `{n} รายการ` · แถวรวม: `รวมเงินออกทั้งเดือน` · เดือนว่าง: `ไม่มีรายการเงินออกในเดือนนี้` · หมายเหตุท้าย: `นับเฉพาะรายการเงินออกที่บันทึกในเครื่องนี้` | ไม่แก้ schema ไม่มี API ใหม่ — หมวดอยู่ในข้อความ `note` เดิม (ส่งให้ server ตามที่บันทึก) · อ่านเฉพาะคำนำหน้ามาตรฐาน ไม่เดาคำ (`ค่าน้ำมัน` ไม่ใช่ `ค่าน้ำ`) · ยอดรวมทุกกลุ่ม = ยอดเงินออกของเดือน (สตางค์) · 🔴 จัดเดือนตามวันที่ของรายการ (`createdAt` เวลาเครื่อง) **ไม่ใช่ตามกะ** — รายการ 00:30 วันที่ 1 พ.ย. ในกะที่เปิด 31 ต.ค. นับเป็นเดือน พ.ย. ที่นี่ แต่ยังอยู่ในยอดลิ้นชักของกะนั้น (`drawerCash` นับตามกะ) ตั้งใจให้ต่างกัน อย่าแก้ให้ตามกะ · `domain/reports/drawer_expense.dart` |
| รายงานปิดกะ → ปุ่มพิมพ์รายการบิล โอน/QR ให้ติ๊กเทียบแอปธนาคาร (pain point 1a, `docs/research/pain-points-ai-leverage-2026-10-23.md` §4.1, 2026-10-23) — **agent ร่าง รอเจ้าของรับรอง** | ปุ่มใต้แถว `โอน/QR`: `พิมพ์รายการ โอน/QR` · หัวหน้า: `รายการบิล โอน/QR` · แถบวันที่: `วันที่ {วันที่}` + ปุ่ม `เลือกวันที่` · หัวกระดาษ: `รายการบิล โอน/QR` / `วันที่ {วันที่}` · หัวกลุ่ม: `{ชื่อเล่นบัญชี} ({n} บิล)` (บัญชีที่ลบ/ไม่ระบุ ใช้ `บัญชีที่ลบแล้ว` / `ไม่ระบุบัญชี` ที่รับรองแล้ว) · หัวตาราง: `เวลา` / `เลขที่บิล` / `ยอด` / `ตรวจ` · แถวคืนเงินโอน: `คืนเงิน {เลข CN}` ยอดติดลบ · ท้าย: `รวม โอน/QR ({n} บิล) {ยอด}` · วันไม่มีบิล: `ไม่มีบิล โอน/QR ในวันนี้` · ท้ายหน้า: `พิมพ์เมื่อ {วันเวลา}` | `qr_bill_ticklist.dart` · ยอดต่อบัญชี = แถวบัญชีของรายงานปิดกะ (`qrAccountRows(NetSales.qrByAccount)` ตัวเดียวกัน) · ไม่รวมบิลที่ยกเลิกเอง (ยกเลิกในวันหลัง = ยังนับในวันที่ขาย) · บิลที่คืนครบ (auto-void) ยังอยู่เต็มยอด และใบลดหนี้ที่คืนเงินแบบ `โอน` เป็นแถวติดลบในวันที่คืน ใต้บัญชีของบิลเดิม · คืนเป็นเงินสด/หักเครดิตไม่อยู่ในรายการ · อ่านข้อมูลในเครื่องเท่านั้น (API build: เห็นเฉพาะบิลของเครื่องนี้ เหมือนรายงานปิดกะ) · ไฟล์ `qr-YYYY-MM-DD.pdf` |
| หน้าช่าง → รายละเอียดช่าง → ใบแจ้งยอด/ใบวางบิล A4 พร้อมอายุหนี้ (pain-points survey 2026-10-23 §4.2, `feat/mechanic-credit-statement`) — **agent ร่าง รอเจ้าของรับรอง** | ปุ่ม: `พิมพ์ใบแจ้งยอด` · แถบหัวหน้าพรีวิว: `ใบแจ้งยอด {code}` · หัวกระดาษ: `ใบแจ้งยอด / ใบวางบิล` / `STATEMENT` · `ช่าง · MECHANIC` · `วันที่` · หัวตาราง: `#` / `วันที่` / `เลขที่บิล` / `อายุ (วัน)` / `ยอดค้าง` · บรรทัดยอดที่ไม่มีบิล: `ยอดยกมา/ไม่มีบิลอ้างอิง` · กรณีไม่มียอด: `ไม่มียอดค้างชำระ` · อายุหนี้: `อายุหนี้` / `0–30 วัน` / `31–60 วัน` / `61–90 วัน` / `เกิน 90 วัน` · ยอดรวม: `ยอดค้างชำระรวม {฿}` · ยอดติดลบ: `ชำระเกิน {฿}` · หมายเหตุใต้ยอด: `ยอดค้างรวมตามบัญชีช่างของร้าน แจกแจงย้อนจากบิลเครดิตล่าสุด` · ช่องลงชื่อ: `ผู้วางบิล · ISSUED BY` / `ผู้รับวางบิล · RECEIVED BY` · ชื่อไฟล์: `statement-{code}-YYYY-MM-DD.pdf` (ไม่มีชื่อช่าง — PDPA) | 🔴 ยอดรวม = `creditBalance` ที่เก็บไว้ทุกสตางค์ (บิลกับการชำระรวมกันไม่ได้เท่ายอดโดยโครงสร้าง) · ยอด ≤ 0 = `ไม่มียอดค้างชำระ` ไม่มีบรรทัดบิล/ยอดยกมา ยอดรวมพิมพ์ ฿0.00 และถ้าติดลบ (import legacy / discard / sync ไม่ปัดที่ 0) พิมพ์ `ชำระเกิน` เป็นยอดบวก ไม่พิมพ์หนี้ติดลบ · บิลที่ลงวันที่หลังวันออกเอกสาร (นาฬิกาเครื่องเดินเร็ว) นับอายุ 0 วัน · กระจายย้อนจากบิล `เครดิตช่าง` ล่าสุด แต่ละบิลหักคืนแบบ `หักจากเครดิต` ของบิลนั้นเอง · ข้ามบิล void ด้วยมือ (`voidReason` ไม่ว่าง หรือ void โดยไม่มีใบคืน = void แบบ legacy) · ส่วนที่บิลอธิบายไม่ได้ขึ้นเป็นบรรทัด `ยอดยกมา/ไม่มีบิลอ้างอิง` เฉพาะเมื่อ ≠ 0 (บน API build บิลจากเครื่องอื่นไม่อยู่ใน Drift จึงตกมาบรรทัดนี้) · แสดงผลเท่านั้น ไม่เขียนอะไรลง DB · อ่านข้อมูลในเครื่องผ่าน repository ใช้ได้ทั้ง Drift build และ API build และตอนออฟไลน์ · เงื่อนไขเครดิตกี่วัน / ส่ง PDF ทาง LINE (PDPA) ยังรอเจ้าของตัดสิน |
| หน้าตั้งค่า → ทั่วไป → เลขประจำตัวผู้เสียภาษี + สาขา (VAT, เจ้าของร้านอนุมัติ 2026-10-23, `feat/vat-sales-report`) — **agent ร่าง รอเจ้าของรับรอง** | ช่อง: `เลขประจำตัวผู้เสียภาษี (13 หลัก)` · `สาขา (00000 = สำนักงานใหญ่)` · ข้อความผิด: `เลขประจำตัวผู้เสียภาษีต้องเป็นตัวเลข 13 หลัก` · `เลขสาขาต้องเป็นตัวเลข 5 หลัก (สำนักงานใหญ่ = 00000)` · ป้ายสาขา: `สำนักงานใหญ่` / `สาขาที่ {n}` | ตรวจก่อนบันทึก (ช่องว่าง/ขีดในเลขผู้เสียภาษีถือเป็นตัวคั่น เก็บเป็นตัวเลข 13 หลัก · ปล่อยว่าง = ลบค่า) · ไม่ตรวจ check digit — เอกสารค้นคว้าไม่ได้ให้สูตร · สาขา 5 หลักเป็นสมมติฐานของ agent [ยังไม่ยืนยัน, O4] · บันทึกผ่าน `updateSettings` เดิม: API build = `PATCH /settings` ออนไลน์เท่านั้น ถูกปฏิเสธตอน Degraded และเขียน Drift จากคำตอบ server เท่านั้น · Drift build เขียนในเครื่อง |
| หน้าตั้งค่า → ส่งออก CSV → รายงานภาษีขาย (สำหรับ ภ.พ.30, เจ้าของร้านอนุมัติ 2026-10-23, `feat/vat-sales-report`; สเปก `docs/research/thai-vat-abbreviated-invoice-2026-10-23.md` §3 §4 §7.4) — **agent ร่าง รอเจ้าของรับรอง** | หัวข้อ: `รายงานภาษีขาย (สำหรับยื่น ภ.พ.30)` · คำอธิบาย: `สรุปยอดขายรายวันและใบลดหนี้ของเดือนที่เลือก แยกมูลค่าสินค้ากับภาษีมูลค่าเพิ่ม` · ข้อความเตือน: `รายงานนี้เป็นตัวช่วยเตรียมยื่นภาษี ไม่ใช่เอกสารทางภาษี กรุณาตรวจตัวเลขกับนักบัญชีหรือสรรพากรก่อนยื่น` · ปุ่มเดือน: `เดือนก่อน` / `เดือนถัดไป` · หัวรายงาน: `เลขประจำตัวผู้เสียภาษี {X-XXXX-XXXXX-XX-X}` / `ยังไม่ได้กรอกเลขประจำตัวผู้เสียภาษี — กรอกได้ที่ ตั้งค่า → ทั่วไป` · `สถานประกอบการ {สำนักงานใหญ่/สาขาที่ n/-}` · `อัตราภาษี {r}%` · `ใช้อัตราภาษีปัจจุบันในหน้าตั้งค่า ({r}%) กับทุกเดือน ถ้าเดือนที่เลือกใช้อัตราอื่น ตัวเลขจะไม่ตรง` (CSV: `อัตราภาษีที่ใช้คำนวณ`) · บรรทัดรายวัน: `รวม {n} บิล` · `ยกเลิก (ไม่นับ): {RC…}` · `เลขไม่ต่อเนื่อง (แสดงใบแรก / ใบสุดท้ายตามเวลา)` · บรรทัดใบลดหนี้: `ใบลดหนี้ {CN} · อ้างอิง {RC}` · `มูลค่า {฿} · VAT {฿}` · ท้ายรายงาน: `ยอดขายในเดือนนี้ (ภ.พ.30 ช่อง 1)` · `ยอดขายที่ต้องเสียภาษี (ภ.พ.30 ช่อง 4)` · `ภาษีขายเดือนนี้ (ภ.พ.30 ช่อง 5)` · หมายเหตุการคำนวณ: `ราคาขายรวม VAT แล้ว · VAT = ยอดรวม × {r}/(100+{r}) ปัดเศษเป็นสตางค์ทีละบรรทัด (รายวัน/รายใบลดหนี้) · ช่อง 2 (อัตรา 0%) และช่อง 3 (ยกเว้น) ถือเป็น 0 · เลขช่องอ้างอิงแบบ ภ.พ.30 พิมพ์ 2568 กรุณาเทียบกับแบบที่ใช้ยื่นจริง` · ว่าง: `ไม่มีบิลขายหรือใบลดหนี้ในเดือนนี้` · โหลดไม่ได้: `โหลดรายงานไม่สำเร็จ: {error}` · ปุ่ม: `ดาวน์โหลด CSV` · CSV: `รายงานภาษีขาย` · `เดือนภาษี` · `ชื่อผู้ประกอบการ` · `การคำนวณ` · หัวตาราง `ลำดับ` / `วันที่` / `เลขที่เอกสาร` / `อ้างอิงเอกสารเดิม` / `ชื่อผู้ซื้อ` / `เลขประจำตัวผู้เสียภาษีผู้ซื้อ` / `สาขา (ผู้ซื้อ)` / `มูลค่าสินค้า (ไม่รวม VAT)` / `ภาษีมูลค่าเพิ่ม` / `รวม` / `หมายเหตุ` · `ยอดขายรวม VAT สุทธิ` · ชื่อไฟล์ `sales-tax-YYYY-MM.csv` | 🔴 ไม่พิมพ์คำว่าใบกำกับภาษีอย่างย่อที่ใดเลย (รอ ภ.พ.06, O1) และไม่แตะใบเสร็จ · บิลรวมเป็นบรรทัดเดียวต่อวันต่อชุดเลข RC (N89 ข้อ 7(2); ชุดเลข = prefix `RCnn` = เครื่องขายหนึ่งเครื่อง) · พิมพ์ช่วง "แรก–สุดท้าย" เฉพาะเลขแบบเรียง `RCnn-YYYY-MM-nnnn` · เลขแบบ Drift build (`docNo('RC')` = เลข epoch + hex สุ่ม ไม่ต่อเนื่อง วนทุก ~27.8 ชม.) แสดงใบแรก / ใบสุดท้ายตามเวลา พร้อมหมายเหตุ `เลขไม่ต่อเนื่อง` · ใบลดหนี้บรรทัดละใบ ยอดติดลบ ลงตามวันที่ของใบลดหนี้ (N89 ข้อ 7(10), P80 ข้อ 5) · void ด้วยมือในเดือนนั้น (ไม่มีใบลดหนี้) ไม่นับยอด แต่ระบุเลขในหมายเหตุ · void ที่ทำหลังสิ้นเดือน ยังนับในเดือนที่ขาย (อ่าน ณ สิ้นเดือน แบบ `toReportLites(asOf:)`) เดือนที่ยื่นแล้วจึงไม่เปลี่ยน — แต่ไม่ขึ้นเป็นบรรทัดติดลบในเดือนที่ยกเลิก: ควรขึ้นหรือไม่ **ถามนักบัญชี [ยังไม่ยืนยัน]** · อัตราภาษี = ค่าปัจจุบันใช้กับทุกเดือน (ไม่มีประวัติอัตรา) · void อัตโนมัติจากคืนครบ = บิลยังนับในวันที่ขาย และใบลดหนี้หักในเดือนที่ออก (กฎเดียวกับ `NetSales`) · เงินคิดเป็นสตางค์ ปัดครึ่งขึ้น (ห่างจากศูนย์) ทีละบรรทัด — รายวันหรือรายบิล เอกสารให้ถามนักบัญชี [ยังไม่ยืนยัน, O5] · ช่อง 1 = ฐานภาษีไม่รวม VAT [ยังไม่ยืนยัน] · ลำดับคอลัมน์ตามแบบแนบท้าย N89 [ยังไม่ยืนยัน] · CSV เงินติดลบใส่วงเล็บ `(107.00)` เพราะ `csvSafe` จะเติม `'` หน้าเครื่องหมายลบ · ค่าเริ่มต้น = เดือนที่แล้ว (เดือนที่ยื่น) · อ่านข้อมูล Drift ในเครื่องผ่าน repository ใช้ได้ทั้ง Drift build และ API build (บิลจากเครื่องอื่นที่ไม่อยู่ใน cache ไม่ถูกนับ — ร้านมีเครื่องขายเครื่องเดียว) |
| หน้าสินค้า/สต็อก — คำไทยแทนคำอังกฤษ (2026-12-26) — สถานะสต็อก: **เจ้าของขอ** · ที่เหลือ: **agent ร่าง รอเจ้าของรับรอง** | สถานะ: `มีของ` / `ใกล้หมด` / `หมด` · หัวคอลัมน์ `ขั้นต่ำ` · `กำไร %` (เดิม `Margin %`) · ประวัติสต็อก: `ขาย` / `คืนสินค้า` / `ยกเลิกบิล` / `รับสินค้า` / `ปรับเพิ่ม` / `ปรับลด` · หมายเหตุตั้งต้นของการปรับ: `ปรับเอง` | `products_screen.dart` — เปลี่ยนเฉพาะที่แสดง: ค่าที่เก็บและส่ง server ยังเป็น `sale` `return` `void` `receive` `adjustment-in` `adjustment-out` และ `Manual adjustment` · ชนิดที่ไม่รู้จักแสดงค่าดิบ |

#### ข้อความ platform-ui (แผงผู้ดูแลแพลตฟอร์ม, #443 UX pass 2026-10-03) — **เจ้าของโปรเจกต์รับรองทั้งหมด 2026-10-07**

`server/docker/platform-ui/html/app.js` / `index.html` — ops เห็นเท่านั้น ไม่ขึ้นที่หน้าร้าน · ค่าดิบ (enum / ISO) อยู่ใน `title` ของช่องเสมอ

| จุด UI | ข้อความไทย (เจ้าของโปรเจกต์รับรอง 2026-10-07) | หมายเหตุ |
|---|---|---|
| ป้ายสถานะร้าน | `ใช้งานอยู่` / `ระงับชั่วคราว` / `ปิดถาวร` | `active` / `suspended` / `closed` · หน้ารายละเอียดแสดงหลังป้าย `สถานะปัจจุบัน:` (คำเดิม ย้ายออกจากบรรทัด meta) |
| ป้ายแผน | `พื้นฐาน` / `สาธิต` / `ทดสอบโหลด` | `basic` / `demo` / `loadtest` |
| ป้ายสถานะงานนำเข้า | `รอคิว` / `กำลังนำเข้า` / `สำเร็จ` / `ล้มเหลว` | `queued` / `running` / `succeeded` / `failed` |
| ป้ายบทบาทอุปกรณ์ | `เครื่องขาย` / `หลังร้าน` | `pos` / `backoffice` |
| error ที่ไม่มีข้อความไทยที่รับรองแล้ว | `ทำรายการไม่สำเร็จ ({code}): {message จาก server}` | ใช้ข้อความ §8 แทนเฉพาะ `RATE_LIMITED` (รับรองแล้ว), `DEVICE_ALREADY_RETIRED` (`เครื่องนี้ถูกปลดไปแล้ว` — เจ้าของโปรเจกต์เลือก 2026-09-15) และ `TENANT_CLOSED` (ใหม่ในงานนี้) — และตั้งแต่ 2026-10-07 `INVALID_TENANT_ID`, `DEVICE_ALREADY_ENROLLED`, `OWNER_NOT_FOUND` (ข้อความ §8 ที่เจ้าของโปรเจกต์รับรองแล้ว 2026-10-07 — `app.js` `ERROR_TEXT`) |
| login ผิด (401 ที่ `/platform/auth/token`) | `ชื่อผู้ใช้หรือรหัสผ่านไม่ถูกต้อง` | |
| 401 ของคำขออื่น | `เซสชันหมดอายุ กรุณาเข้าสู่ระบบใหม่` | กลับหน้า login · login แล้วกลับไปหน้าเดิม (`#tenant/<id>`) |
| ตารางว่าง | `ยังไม่มีร้านในระบบ — สร้างร้านแรกได้จากฟอร์มด้านบน` · `ร้านนี้ยังไม่มีอุปกรณ์` · `ยังไม่เคยนำเข้าข้อมูลให้ร้านนี้ (0 งาน) — แผงนี้และ CLI ยังไม่มีคำสั่งนำเข้าข้อมูล` | งานนำเข้า 0 แถว = ไม่เคยมีการนำเข้าเลย (ยังไม่มีปุ่ม/CLI นำเข้า) |
| สำเร็จ | `เปลี่ยนสถานะร้านเป็น "{สถานะ}" แล้ว` · `ออกรหัสลงทะเบียนใหม่ให้อุปกรณ์ {deviceId} แล้ว` · `ออกรหัสผ่านชั่วคราวใหม่แล้ว — รหัสเดิมของเจ้าของร้านใช้ไม่ได้อีก` | แสดงในการ์ดของปุ่มที่กด |
| ร้านปิดถาวรแล้ว (ไม่มีปุ่มสถานะ) | `ร้านนี้ปิดถาวรแล้ว — เปลี่ยนสถานะไม่ได้อีก` | |
| กล่องยืนยันปิดร้าน (แทน `window.confirm`) | หัวข้อ `ปิดร้านถาวร (close tenant)` · `ปิดร้านแล้วเปิดกลับไม่ได้อีก — ร้านจะใช้งานระบบไม่ได้ทันที` · `พิมพ์รหัสร้าน "{code}" เพื่อยืนยัน` · ปุ่ม `ยกเลิก` / `ปิดร้านถาวร` | ปุ่มปิดร้านกดได้เมื่อพิมพ์รหัสร้านตรงเท่านั้น |
| การ์ดบัญชีเจ้าของร้าน | หัวข้อ `บัญชีเจ้าของร้าน (Owner account)` · `ชื่อผู้ใช้` · `ชื่อที่แสดง` · `สถานะรหัสผ่าน`: `ยังใช้รหัสผ่านชั่วคราว — ต้องเปลี่ยนตอนเข้าสู่ระบบ` / `ตั้งรหัสผ่านเองแล้ว` · `รหัสผ่านชั่วคราวหมดอายุ` (+ ` (หมดอายุแล้ว)`) · `เปลี่ยนรหัสผ่านล่าสุด` | จาก `GET /platform/tenants/:id` → `owner` (ไม่มี hash ไม่มีรหัสผ่าน) · ไม่มีเจ้าของ: ใช้ข้อความ `OWNER_NOT_FOUND` |
| งานนำเข้า | คอลัมน์ `เริ่ม` / `เสร็จ` / `ผล / ข้อผิดพลาด` · ผล: `แถวแทนที่สร้าง (tombstone): สินค้า {n} · ลูกค้า {n} · ช่าง {n} · ตัดผู้จำหน่าย {n}` | จาก `import_jobs.result` |
| หมายเหตุเวลา | `เวลาทั้งหมดในหน้านี้เป็นเวลาไทย (Asia/Bangkok)` | วันที่แสดงแบบ `3 ต.ค. 2569 14:05` |
| แทนที่อุปกรณ์ที่หาย (#476 `POST …/devices/{deviceId}/replace`) | ปุ่มในตาราง: `แทนที่อุปกรณ์ (replace)` (เฉพาะเครื่องที่ผูกแล้วและยังไม่ปลด)<br>กล่องยืนยัน: หัวข้อ `แทนที่อุปกรณ์ {deviceId} ({label})` · `ใช้เมื่ออุปกรณ์นี้หายหรือถูกล้างข้อมูลเบราว์เซอร์ไปแล้วเท่านั้น — ระบบจะปลดอุปกรณ์นี้ทันที และสร้างอุปกรณ์ใหม่ (เลขเครื่องใหม่) พร้อมรหัสลงทะเบียนสำหรับผูกเครื่องใหม่` · ช่อง `ป้ายชื่ออุปกรณ์ใหม่ (ไม่บังคับ — เว้นว่างเพื่อใช้ชื่อเดิม)` · ปุ่ม `ยกเลิก` / `แทนที่อุปกรณ์`<br>ขั้นบังคับ (หลัง 409): `DEVICE_HAS_OPEN_SHIFT` → `อุปกรณ์นี้ยังมีกะเปิดอยู่ — ถ้าบังคับแทนที่ กะนี้จะถูกปิดอัตโนมัติแบบไม่ได้นับเงิน และขึ้นเป็นรายการรอตรวจสอบให้เจ้าของร้าน` · `DEVICE_HAS_UNSYNCED_OPS` → `อุปกรณ์นี้ยังมีรายการค้างส่ง — ถ้าบังคับแทนที่ รายการเหล่านั้นอาจไม่ได้ส่งเข้าระบบ และขึ้นเป็นรายการรอตรวจสอบให้เจ้าของร้าน` · ช่อง `เหตุผลที่บังคับแทนที่ (จำเป็น)` · ปุ่ม `บังคับแทนที่อุปกรณ์`<br>รหัสครั้งเดียว: หัวข้อ `อุปกรณ์ใหม่ {id} ({label}) แทนอุปกรณ์ {retiredDeviceId}` (ป้าย/หมายเหตุใช้ของ reissue เดิม)<br>สำเร็จ: `ปลดอุปกรณ์ {retiredDeviceId} และสร้างอุปกรณ์ใหม่ {id} แล้ว` | ปุ่มบังคับกดได้เมื่อกรอกเหตุผลแล้วเท่านั้น (server ปฏิเสธ `force` ที่ไม่มี `note`) · บังคับหนึ่งครั้งครอบทั้งสองเหตุ · ไม่บังคับตั้งแต่แรก — ต้องให้ server บอกเหตุก่อน · `DEVICE_NOT_ENROLLED` ไม่เกิดจาก UI (ปุ่มแสดงเฉพาะเครื่องที่ผูกแล้ว) — ถ้าเกิดขึ้นเป็นข้อความสำรอง |

#### ข้อความ UI/UX polish (#693, 2026-10-11) — **เจ้าของโปรเจกต์รับรองทั้งหมด 2026-10-12**

ข้อความใหม่ทุกจุดจากรอบปรับ UI/UX (คำแนะนำ, tooltip, หัวคอลัมน์, ข้อความเตือนในฟอร์ม) — รายการเต็มพร้อมตำแหน่งอยู่ในหัวข้อ
"New Thai strings" ของ `docs/research/ui-ux-audit-2026-10-11/A-…F-*.md` ไม่ลอกตารางมาไว้ที่นี่ · ไม่มีข้อความเดิมถูกแก้ ยกเว้นปุ่มลัดรับชำระช่าง
`+฿100` → `฿100` (ปุ่มแทนที่ยอด ไม่ได้บวกเพิ่ม)

รวมคำที่ซ้ำความหมายกันเหลือคำเดียว (เจ้าของโปรเจกต์เลือก 2026-10-12):

| ความหมาย | ใช้คำนี้ | เลิกใช้ |
|---|---|---|
| tooltip ปุ่ม ✕ ล้างช่องค้นหา | `ล้างคำค้นหา` | `ล้างคำค้น` |
| กรอกชื่ออย่างน้อยหนึ่งภาษา (สินค้า / ลูกค้า) | `กรอกชื่อไทยหรืออังกฤษอย่างน้อย 1 ช่อง` | `กรอกชื่อ EN หรือ TH อย่างน้อยหนึ่งช่อง` |
| ปุ่มโหลดใหม่หลังโหลดไม่สำเร็จ (จุดที่เพิ่มใน #693) | `ลองใหม่อีกครั้ง` | `ลองใหม่` (ปุ่มเดิมหน้า "รอตรวจ" ยังเป็น `ลองใหม่` — ข้อความเดิม ไม่แก้) |

#### สถานะ "ยังไม่ทราบผลการขาย" — **ไม่ใช่ error code** (#220, เจ้าของโปรเจกต์ 2026-09-15)

`POST /sales` ที่ **server ไม่ได้ตอบคำตัดสิน** (timeout, socket หลุด, 5xx รวม 502/504 ของ nginx, 429,
`503 IDEMPOTENCY_KEY_IN_FLIGHT` — คือทุกอย่างที่ `isVerdict` ไม่นับ) **ไม่ใช่ "ขายไม่สำเร็จ"**: บิลอาจ commit
ไปแล้ว แค่คำตอบหาย เดิมหน้า Checkout ขึ้น `ขายไม่สำเร็จ: เกิดข้อผิดพลาดในการเชื่อมต่อกับเซิร์ฟเวอร์` ซึ่งชวนให้แคชเชียร์
แก้ตะกร้าแล้วตีบิลใหม่ → id + `Idempotency-Key` ใหม่ → **บิลซ้ำ ตัดสต็อกสองรอบ**

**ข้อตัดสิน: แก้ด้วย outbox (`q2`) ไม่ทำ stopgap ใน phase 1.** บิล/ใบลดหนี้/รายการลิ้นชักที่ server ไม่ตอบ
**เก็บลงคิวในเครื่อง** (id + `Idempotency-Key` ผูกกับ op ตั้งแต่ก่อนส่ง แบบเดียวกับ `pending_credit_payments` ของ #24)
แคชเชียร์ขายบิลต่อไปได้ พอเน็ตกลับมาค่อยส่งด้วย key เดิม — ไม่มีการล็อกตะกร้า ไม่มีปุ่มยกเลิก

> 🔄 **แก้ 2026-09-27 (เจ้าของโปรเจกต์, #452 — `08_PHASE2_SPEC.md` §5):** เข้าคิวในเครื่อง**เฉพาะ transport
> failure** (timeout, socket หลุด) ด้วย id + key เดิม · 5xx / 429 / `503 IDEMPOTENCY_KEY_IN_FLIGHT` **ไม่เข้าคิว** —
> จอดความพยายามไว้ (id + key เดิม) แสดงข้อความ error ให้กดซ้ำ แล้ว server replay (`ApiSalesRepository` ·
> ลูกค้า/รับชำระช่างตามมาใน #645) · 503 `IN_FLIGHT` แสดง `คำขอก่อนหน้ากำลังดำเนินการ กรุณารอสักครู่` (เจ้าของโปรเจกต์
> 2026-10-06, §8) · ย่อหน้าข้างบนเป็นข้อตัดสินเดิม 2026-09-15 เก็บไว้เป็นประวัติ
>
> 🔄 **แก้ 2026-12-26 (เจ้าของโปรเจกต์):** 5xx / 429 / คำตอบอ่านไม่ได้ — เครื่องถาม `POST /sales/:id/settle` (§3.1) เองหนึ่งครั้ง
> ได้คำตอบเด็ดขาดทันที: บันทึกแล้ว = ใบเสร็จตามปกติ · ไม่ได้บันทึก = `ขายไม่สำเร็จ` ขายใหม่ได้เลย · ถามแคชเชียร์เฉพาะตอนที่ server
> ตอบไม่ได้ ระหว่างนั้นสินค้าของบิลนั้นขายไม่ได้และปิดกะไม่ได้ แต่สินค้าอื่นขายต่อได้

เหตุผลที่ทำได้โดยไม่ต้องรอ reconciliation เต็มรูป: **ร้านมีเครื่อง `pos` เครื่องเดียว** (ADR-0004) จึงเป็นผู้เดียวที่ตัดสต็อก
และขยับยอดหนี้ช่าง — ข้อมูลในเครื่องถูกต้อง เช็คสต็อกและวงเงินเครดิต (dialog เดิม + `overrideCreditLimit` ที่ติดไปกับ op, #194)
ในเครื่องได้ก่อนเข้าคิว บิลที่ถูกปฏิเสธตอน push จึงเหลือแค่เคสที่เครื่อง `backoffice` เปลี่ยนข้อมูลระหว่างเน็ตหลุด
(ปรับสต็อกลด ลบสินค้า แก้วงเงิน) ซึ่งยังต้องมีที่ให้คนมาตัดสิน (q3) · เลขใบเสร็จ offline ต้องผ่าน #189/#190

- ข้อความเมื่อบิลเข้าคิว: `บันทึกการขายแล้ว รอส่งเข้าระบบ` — เจ้าของโปรเจกต์เลือก 2026-09-15 (#228) · รับรองรวมถ้อยคำหน้าร้าน 2026-10-07 (เจ้าของโปรเจกต์ พูดแทนร้าน)
- op ที่ server ปฏิเสธตอน push: **แถบแดงค้างบนหน้าขาย** จนกว่าจะมีคนกดเข้าไปจัดการ (เจ้าของโปรเจกต์ 2026-09-15, #228) — ถ้อยคำในแถบยังไม่ตั้ง
- **ก่อน `q2` ลง** หน้า Checkout ยังเป็นพฤติกรรมเดิม (phase 1 ไม่ cutover — ร้านใช้ Drift build)

### 8.2 ⚠️ วงเงินเครดิตช่าง — **ไม่ใช่ error**

> **หมายเหตุ #21:** "ไม่ใช่ error" หมายถึง *ไม่ใช่การปฏิเสธขาย* — server ยังต้องตอบ `409 CREDIT_LIMIT_EXCEEDED` เมื่อบิลไม่มี flag เพื่อให้ client รู้ว่าต้องแสดง dialog (ดูข้อสุดท้ายด้านล่าง) แต่บิลเดิมส่งซ้ำพร้อม `overrideCreditLimit: true` ผ่านเสมอ

เวอร์ชันแรกของเอกสารนี้เขียนไว้ว่า `CREDIT_LIMIT_EXCEEDED → 403` ซึ่ง **ผิด**
ของจริงเป็น **confirm dialog ให้ override ได้**:
`'เกินวงเงินเครดิต! ยอดค้างใหม่ … ยืนยันขายเครดิต?'` — ร้านขายเกินวงเงินให้ช่างประจำอยู่ทุกวัน

→ ทำเป็น 403 = **ปิดการขายที่ร้านทำเป็นปกติ** ที่ถูกคือ:
* `GET /mechanics` ส่ง `creditBalance` / `creditLimit` มาให้ client เตือนเอง
* `POST /sales` รับ `"overrideCreditLimit": true` ใน body
* server **บันทึกลง `audit_log`** ว่า override ตอนไหน ด้วยยอดเท่าไหร่ ใครทำ
* ถ้าเกินวงเงินแต่ body **ไม่มี** flag → server ตอบ `409 CREDIT_LIMIT_EXCEEDED` พร้อม `details { creditLimit, creditBalance, newBalance }` — client แสดง dialog เดิมแล้วส่งบิลเดิมซ้ำพร้อม `overrideCreditLimit: true` (#21; flag บนบิลที่ไม่เกินวงเงินไม่เขียน audit)

---

## 9. เป้าหมาย load test (k6) — ผูกกับเกณฑ์ในคอร์ส

> 🔴 **ต้องปิดหรือขยาย rate limit ให้ tenant ที่ใช้ทำ k6 ก่อนยิงโหลด** (ตั้ง `tenants.plan = 'loadtest'`
> ตาม ADR-0006) — ไม่งั้นตัวเลขที่ได้คือ **การวัด rate limiter ของตัวเอง ไม่ใช่การวัดระบบ**
> เพราะ guard จะเริ่มตอบ `429` ก่อนที่ NestJS/PostgreSQL/Redis จะเข้าใกล้ขีดจำกัดจริงด้วยซ้ำ
> ตัวเลขแบบนั้นส่งอาจารย์ไปก็ไม่มีความหมาย

| สถานการณ์ | โหลด | เกณฑ์ผ่าน |
|---|---|---|
| `GET /products` (read-heavy) | 1,000 VUs | p95 < 200ms, cache hit > 90%, error < 0.1% |
| `POST /sales` (write-heavy) | 200 VUs ยิงสินค้าชุดเดียวกัน | **สต็อกห้ามติดลบแม้แต่ครั้งเดียว**, ไม่มีบิลซ้ำ, p95 < 500ms |
| ยิง `POST /sales` ซ้ำด้วย Idempotency-Key เดิม 5 ครั้ง | 100 VUs (owner accepted 27 VU, 2026-10-07 — 3 เครื่อง × 9 ตามงบ burst ของ `perip`, #380/PR #654) | สร้างบิลเดียว, ตัดสต็อกครั้งเดียว |
| Mixed (80% read / 20% write) | 500 VUs, 10 นาที | ไม่มี connection pool หมด, replication lag < 1s |

🔴 **วิธีวัด latency ให้สะอาด — เคาะแล้ว 2026-09-15 (owner, issue #251):** ยิงจาก**หลายเครื่องพร้อมกัน**
(สามเครื่องทีม บน campus network) แต่ละเครื่องอยู่ใต้ `limit_req zone=perip rate=30r/s burst=60` ของ
Nginx เอง (ห้ามยกเว้น `perip` ให้ — ตัวจำกัดต้องเข้มเท่าที่ร้านจริงเจอ) ผล metrics ส่งเข้า Prometheus
ของ VM ผ่าน `--web.enable-remote-write-receiver` (`deploy/compose/monitoring.yml`) หลัง Nginx ที่
`location /prometheus-remote-write/` (allowlist + Basic Auth, `server/docker/nginx/nginx.conf`)
รวมผลใน Grafana. เหตุผลที่ยิงจากเครื่องเดียวผ่าน Nginx วัดไม่ได้สะอาด, SSH tunnel วัดได้แค่ tunnel,
และ k6 บน VM เองแย่ง CPU กับ server — ดู `docs/handoff_log/close3-demo-deploy-2026-09-15.md` §4.1.
สูตรแบ่งโหลดต่อเครื่อง (`SAFE_RATE_PER_SHARD` = 24r/s, 80% ของ 30r/s; `SAFE_BURST_PER_SHARD` = 45
requests, 75% ของ burst=60) อยู่ที่ `server/test/k6/lib/shard.js`; ขั้นตอนเต็มอยู่ที่
`server/test/k6/README.md`. **p95/p99 เป็นค่าต่อเครื่อง ไม่ใช่ค่าเฉลี่ยรวม** — k6's remote-write
คำนวณ percentile ในเครื่องตัวเอง รวมทีหลังไม่ได้ (ไม่ใช่สถิติเชิงเส้น) — ทุกเครื่องต้องผ่านเกณฑ์
ของตัวเองแยกกัน.

**Data-integrity proof ที่ต้องแคปหน้าจอส่ง (แบบเดียวกับ assignment):**
`SELECT stock FROM products WHERE id='0198e3a0-1b2c-7d4e-8f50-6a7b8c9d0e12'` ต้องเท่ากับ `สต็อกตั้งต้น − SUM(sale_items.qty)` พอดี และ **ไม่ติดลบ**

---

**ถัดไป:** [`03_ARCHITECTURE.md`](03_ARCHITECTURE.md) — 3 architecture ให้เลือก
