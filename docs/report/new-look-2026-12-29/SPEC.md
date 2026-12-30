# New look (owner's yes 2026-12-29)

The owner: "ยกเครื่อง UXUI ไปรึยัง ทำไมยังโง่เหมือนเดิม", then on the two pictures here: "ทำแบบนี้เลย".
`target-sell.png` and `target-products.png` (1180×820, iPad on its side) **are the binding target**. An
improvement that cannot be seen next to today's screen is not what was asked for.
Money, stock, sync and permission rules do not change: this is presentation only.

## Who it is for
An older counter hand and a new employee, on an iPad, with a customer waiting. They look for a part by name, car or
part number and need three answers: is it here, how many, how much. So the number left is the biggest thing on a row.

## Tokens
| What | Light | Notes |
|---|---|---|
| page | `#E6EBF1` | cool grey; the cream goes everywhere on screen (paper stays white) |
| sheet (tile, table, bill) | `#FFFFFF` | no border and no shadow: the page colour separates |
| ink | `#0B2444` navy | muted text `#4A6070` |
| rail | `#071A33` | the current place is a white block with navy icon and text |
| action | `#C24A0E` | **one per screen**: the main button. No other orange, not on icons, lines or the menu |
| low / out | `#FFE9A8` on `#5F4700` / `#C0392B` with white | a block of colour means state only (small marks for categories and menu icons: owner 2026-12-30, `docs/rules/flutter-client.md`) |
Dark theme: same layout, the existing navy surfaces. Text stays ≥ 4.5:1 (`theme_contrast_test.dart`).
Type: Sarabun; **Barlow Condensed Bold for stock numbers and part numbers only** (Latin and digits, no Thai glyphs).
Name 17/700, second line 14.5, price 20–21/700, total 42/700. Nothing under 13. Radius: 10 for sheets and big buttons,
7–8 for things inside them; no pills. Touch targets ≥ 48 px; the pay button 76 px high.

## Shell
- The navy top bar goes on wide screens (≥ 760): its 59 px belong to the work. The rail is 92 px and goes to the top.
- What the bar said moves to the foot of the rail: connection state (a dot and the word; tap for the full words, the
  number waiting and who is signed in with the shop's name); the owner count stays on ร้านวันนี้. Offline and
  "waits for the owner" keep their banners. The date and clock go: the iPad shows them.
- Phone and narrow windows keep a slim navy bar with the menu button, the page or shop name and the state icon.
- The switcher (screens of one place) stays for บิล, ลูกค้า·ช่าง and ร้านวันนี้, as plain square-cornered segments on the page,
  in line with the page's own search or action where there is room, never a strip with a line under it.
- ขาย and สินค้า have **no switcher row**: `ค้นหารุ่น` is a button at the end of the sell screen's chips row; สั่งซื้อ and the tabs of the
  products screen are in its `งานสต็อก` menu. From those pages there is a visible way back.

## Sell
- Tiles two across at iPad width (one on a phone, three on a wide PC), 92 px at text scale 1.0 and growing with it:
  stock block (58 px, number + เหลือ; yellow when low, red หมด when out), name on one line, second line (English name,
  else the cars it fits), part number in Barlow, price bottom right.
- **A name must be readable**: no "…" on the target's kind of names at 1180.
- A product **with** a picture shows it (square, rounded 7) between the stock block and the text, tap = preview. One without
  shows nothing: never an empty frame.
- In the bill already: the tile gets a navy outline and "ในบิล 2".
- ⭐ keeps a 48 px target at the tile's top right, quiet when off. The chip is `สินค้าโปรด` (the mock-up's "ขายบ่อย" has no data behind it).
- No category dots or badges. Low-stock notice: one slim line that closes, never above the search box.
- Bill: navy head with who it is for (ลูกค้า / ช่าง, empty: two buttons in the head); each line = name, sum, − n +, ชิ้นละ, ✕;
  discount is a quiet row that opens the field; total 42; พักบิล and the pay button.
  Everything the bill can do today stays reachable: price edit, quote, clear, parked bills, points, mechanic difference, notices.
- Payment step: same tokens; big amount, big keys, one orange button.

## Products
- One row: search, `งานสต็อก ▾`, `เพิ่มสินค้า`. One row: ทั้งหมด n / ใกล้หมด n / หมด n, and `ทุกประเภท ▾` at the right end.
- `งานสต็อก`: ตรวจนับสต็อก, พิมพ์ป้าย, สั่งซื้อ, ซัพพลายเออร์, คำนวณราคา, รายงานสต็อก, ค้นหาตามรุ่นรถ, จัดการประเภท, เลือกเพื่อลบ (last, apart).
- Rows of 64 px: stock block, name + second line, part number, category as text, price, cost (as visible as today, same
  rules), `ปรับสต็อก`. A tap on the row opens the product (edit); label printing is in there and in the menu.
  At 1180×820 at least 9 whole rows are seen.
- Portrait and phone: the same row without category and cost columns, or a two-line card.

## Every other screen
Same tokens, one orange button, one row of controls before the content, tables like the products table, amounts at the
right in 700, state as a word with the state colours. Remove borders, tinted boxes and repeated titles that say nothing. Do not
invent features and do not remove any.

## Words
Existing Thai strings stay as they are. A new one is short, plain, and marked `// agent ร่าง — owner approval`; list them in the PR.

## Done means
1. Pictures of the real app at 1180×820, 820×1180, 390×844 (light), and dark + text 1.25 at 1180, looked at next to the target.
2. `dart analyze` clean; every test green. A test that fixed the old look is changed to say the new rule, not deleted; one that
   guards behaviour (stock, money, focus, scan, keyboard) keeps its assertion.
3. No overflow at 1280×800, 1180×820, 820×1180, 390×844, text 1.0 / 1.25, UI zoom as today.
