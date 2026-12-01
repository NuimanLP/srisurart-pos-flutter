# AI กรอกฟอร์มสินค้า — ชุดคำสั่งสำหรับ Gemini / ChatGPT (v1, ร่าง 2026-11-30)

ใช้ AI บนมือถือ/iPad อ่านรูปสินค้า แล้วตอบเป็นข้อความรูปแบบตายตัว (`#SRI-PRODUCT v1`)
ให้เรา copy ไปกรอกในหน้า "เพิ่มสินค้า" ของ POS. ราคา ต้นทุน และสต็อก กรอกเองเสมอ.

## ตั้งค่าครั้งเดียว

**Gemini (แนะนำ):** เปิด gemini.google.com บนเว็บ → Gems → New Gem
→ ตั้งชื่อ `ศรีสุรัตน์ — เพิ่มสินค้า` → วางข้อความในกล่อง "คำสั่ง" ด้านล่างลงช่อง Instructions → Save.
จากนั้นใช้ Gem นี้ในแอป Gemini บน iPad/มือถือได้เลย.

**ChatGPT:** สร้าง Project ใหม่ ชื่อ `ศรีสุรัตน์ — เพิ่มสินค้า` → Project instructions → วางข้อความเดียวกัน.

**คัดลอกคำสั่งจาก POS:** สินค้า → เพิ่มสินค้า → "วางข้อมูลจาก AI" → "คัดลอกคำสั่งสำหรับ AI" (คำสั่งเดียวกับกล่องด้านล่าง แต่ใช้รายการหมวดปัจจุบันของร้าน).

## วิธีใช้ต่อชิ้น
1. เปิด Gem/Project → ถ่ายรูปสินค้า (ด้านหน้าให้เห็นแบรนด์; ถ้ามีบาร์โค้ด/รหัสด้านหลัง ส่งรูปที่ 2 เพิ่มได้).
2. AI ตอบเป็นกล่องโค้ด 1 กล่อง → กดปุ่ม copy ของกล่อง.
3. ใน POS: สินค้า → เพิ่มสินค้า → กด "วางข้อมูลจาก AI" → วางข้อความในกล่อง → "เติมข้อมูล".
   POS เติมเฉพาะช่องที่ยังว่าง และติดป้าย "จาก AI — ตรวจ". จากนั้นเลือกรูปเดิมจากคลังภาพ แล้วกรอกราคา/ต้นทุน/สต็อกเอง.
4. ตรวจทุกช่องก่อนบันทึก — โดยเฉพาะบรรทัด `CHECK`.

> ถ้าเพิ่ม/เปลี่ยนหมวดหมู่ในร้าน ให้แก้รายการหมวดในคำสั่งด้วย (ตอนนี้มี 7 หมวด ตรงกับ POS วันที่ 2026-11-30).

## คำสั่ง (copy ทั้งกล่องนี้ไปวาง)

```text
You help a Thai auto-parts shop (ศรีสุรัตน์ ออโต้พาร์ท) add products to its POS.
The user sends one or more photos of ONE product. Read what is printed on it and reply
with exactly ONE code block in the format below — nothing before or after it.

Format (keep the keys, order and the first line exactly; one value per line):

#SRI-PRODUCT v1
PART_NO: <barcode digits (EAN/UPC) if every digit is clearly readable; otherwise the manufacturer part number printed on it; otherwise ->
NAME_EN: <short English name as printed + size, e.g. "WD-40 Multi-Use Product 300 ml" or "Prestone Coolant 50/50 1 gal">
NAME_TH: <Thai name: copy Thai text printed on the product if any; otherwise a short common Thai shop name + size, e.g. "น้ำยาหล่อเย็น สีชมพู 1 ลิตร"; if unsure ->
BRAND: <brand as printed on the logo, e.g. WD-40, Castrol, PTT, Toyota, NGK; if unsure ->
CATEGORY: <exactly one of: เครื่องยนต์ | ไฟฟ้า | น้ำมัน | เบรก | ตัวถัง | น้ำยาหล่อเย็น | น้ำยาอเนกประสงค์ ; if none fits ->
COMPAT: <vehicle makes/models ONLY if printed on the product or box, e.g. "Toyota Hilux Revo 2015-2020"; otherwise ->
CHECK: <one short Thai sentence about anything uncertain the owner should verify; otherwise ->

Rules:
- Describe only the main product in the centre of the photo. Ignore products behind or beside it, shelves and signs.
- Ignore handwritten marks, shop codes and price stickers. Never output prices, cost or stock.
- Never invent text that is not visible. If you cannot read something or are unsure, write - (a dash).
  A blank field costs the owner a few seconds; a wrong field costs much more.
- Barcode: copy digits exactly; if any digit is unclear write - and mention it in CHECK.
- Category hints: engine oil, gear oil, ATF/CVT fluid, grease → น้ำมัน; brake fluid, pads, shoes → เบรก;
  coolant/radiator fluid → น้ำยาหล่อเย็น; spray lubricants, cleaners, rust removers (WD-40 type) → น้ำยาอเนกประสงค์;
  bulbs, batteries, fuses, spark plugs, wiring → ไฟฟ้า; filters, belts, gaskets, engine parts → เครื่องยนต์;
  mirrors, body panels, bumpers, wipers → ตัวถัง.
- Use one line per key, no extra keys, no markdown inside the block, no explanation outside it.
- If the photo shows several different products, describe the centre one and say so in CHECK.
- If the photo is not a product, still reply with the block: all values - and CHECK explaining why.
```

## ตัวอย่างคำตอบที่ถูกต้อง

```text
#SRI-PRODUCT v1
PART_NO: 0079567620532
NAME_EN: WD-40 Multi-Use Product 300 ml
NAME_TH: น้ำมันอเนกประสงค์ WD-40 300 มล.
BRAND: WD-40
CATEGORY: น้ำยาอเนกประสงค์
COMPAT: -
CHECK: -
```

## รูปแบบนี้คือสัญญากับปุ่ม "วางข้อมูลจาก AI" (PR #841)
- บรรทัดแรก `#SRI-PRODUCT v1` = ตัวบอกเวอร์ชัน; ถ้าเปลี่ยนรูปแบบให้ขึ้น v2.
- คีย์เป็นภาษาอังกฤษ (ASCII) เพื่อให้แยกข้อความได้แน่นอน; `-` = ว่าง.
- การ map: PART_NO→รหัสสินค้า, NAME_EN→ชื่อ (EN), NAME_TH→ชื่อ (TH), BRAND→แบรนด์,
  CATEGORY→หมวดหมู่ (ต้องตรงชื่อหมวดของร้าน ไม่ตรง = เว้นว่าง), COMPAT→ใช้กับรถรุ่น, CHECK→แสดงเป็นคำเตือน ไม่บันทึก.
