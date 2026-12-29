// How the tests find things on the screen: the only file to change when a screen changes.
//
// Flutter draws on a canvas; what a test can hold on to is the accessibility tree, by the Thai words a
// clerk sees. The app switches the tree on when its invisible placeholder is pressed, so the
// production build is tested as it is.
import { expect } from '@playwright/test';

const enableSemantics = () => {
  const timer = setInterval(() => {
    const placeholder = document.querySelector('flt-semantics-placeholder');
    if (placeholder) {
      // In its very middle, as a screen reader does: on a touch device nothing else counts.
      const box = placeholder.getBoundingClientRect();
      const middle = { clientX: box.left + box.width / 2, clientY: box.top + box.height / 2 };
      placeholder.dispatchEvent(new MouseEvent('click', { bubbles: true, ...middle }));
      clearInterval(timer);
    }
  }, 100);
};

export const button = (page, name) => page.getByRole('button', { name }).last();

/** All words on the screen, one space between them. */
export const words = (page) =>
  page.evaluate(() => {
    const own = (e) =>
      e.getAttribute('aria-label') ||
      [...e.childNodes].filter((n) => n.nodeType === 3 || n.tagName === 'SPAN').map((n) => n.textContent).join('');
    return [...document.querySelectorAll('flt-semantics, flt-semantics input')].map(own).join(' ').replace(/\s+/g, ' ');
  });

/** [what]: the words themselves, or a pattern. */
export const see = (page, what, timeout = 30_000) =>
  expect.poll(() => words(page), { timeout, message: `on the screen: ${what}` }).toMatch(what);

/** Goes to a screen by its address, as the menu does. */
export const goTo = (page, route) => page.evaluate((r) => { location.hash = `#${r}`; }, route);

// Flutter takes over a field a moment after it has the focus; a key typed before that is lost.
export async function type(page, field, value) {
  await expect(async () => {
    await field.click();
    await expect(field).toBeFocused({ timeout: 2000 });
    await page.waitForTimeout(150);
    await field.fill(value);
    await page.waitForTimeout(100);
    await expect(field).toHaveValue(value, { timeout: 500 });
  }).toPass({ timeout: 20_000 });
}

/**
 * The barcode scanner: a keyboard that types the whole code within milliseconds and ends with Enter.
 * All keys are sent at once. One after the other they take up to 80 ms each on a busy runner, and then
 * the app takes them for a person typing (it draws the line at 50 ms, scan_keys.dart).
 */
export const scan = (page, code) =>
  Promise.all([...code, 'Enter'].flatMap((key) => [page.keyboard.down(key), page.keyboard.up(key)]));

// ── the login screen ──
export async function openApp(page) {
  await page.addInitScript(enableSemantics);
  await page.goto('/');
  await see(page, /เข้าสู่ระบบ/);
}
export async function enrol(page, code) {
  await button(page, /ผูกเครื่องขายหน้าร้าน/).click();
  await see(page, /ยืนยันผูกเครื่อง/);
  await type(page, page.locator('flt-semantics input').last(), code);
  await button(page, 'ยืนยันผูกเครื่อง').click();
  await see(page, /ผูกเครื่องสำเร็จ/);
}
export async function logIn(page, shop) {
  const fields = page.locator('flt-semantics input');
  await expect(fields).toHaveCount(2);
  await type(page, fields.nth(0), shop.user);
  await type(page, fields.nth(1), shop.pw);
  await button(page, 'เข้าสู่ระบบ').click();
}

// ── the sell screen ──
/** How many products the stock page counts. */
export const seeProducts = (page, count) => see(page, `ทั้งหมด ${count.toLocaleString('en-US')} `);

/** The products are there, [left] of one of them. */
export const seeStock = (page, left, timeout) => see(page, ` ${left} เหลือ`, timeout);

/** Pieces on the bill, 0 when it is empty, null when no bill is on the screen. */
export async function pieces(page) {
  const all = await words(page);
  if (all.includes('ยังไม่มีสินค้า')) return 0;
  const found = /รวม (\d+) ชิ้น/.exec(all);
  return found && Number(found[1]);
}

/** Presses เปิดร้าน with 1,000 baht in the drawer; what comes of it is for the caller. */
export async function openShift(page) {
  await goTo(page, '/cash-drawer');
  await button(page, '฿1,000').click();
  await button(page, 'เปิดร้าน').click();
}

/** A browser that was never here → an enrolled till, logged in, shift open, on an empty bill. */
export async function startTill(page, shop) {
  await openApp(page);
  await enrol(page, shop.posCode);
  await logIn(page, shop);
  await seeStock(page, 20);
  await openShift(page);
  await see(page, /ปิดลิ้นชัก/);
  await goTo(page, '/');
  await expect.poll(() => pieces(page)).toBe(0);
}

const pay = (page) => button(page, /^ชำระเงิน\s+฿/);
const exactMoney = (page) => button(page, /^พอดี/);
const takeCash = (page) => button(page, /^รับเงินสด/);

export async function payCash(page) {
  // Pay pressed while the app was still asking the server opens the payment step by itself, later.
  await expect(pay(page).or(exactMoney(page)).last()).toBeVisible();
  if (!(await exactMoney(page).isVisible())) await pay(page).click();
  await exactMoney(page).click();
  await takeCash(page).click();
}
/** Presses every button on the way to a paid bill, as far as the app lets us. */
export async function tryToPay(page) {
  for (const next of [pay(page), exactMoney(page), takeCash(page)]) {
    await next.click({ timeout: 3000 }).catch(() => {});
    await page.waitForTimeout(700);
  }
  await page.waitForTimeout(2000);
}
export const seeSold = (page, timeout) => see(page, /ขายสำเร็จ/, timeout);
export async function nextBill(page) {
  await button(page, 'ปิด').click();
  await see(page, /ยังไม่มีสินค้า/);
}
export async function discount(page, baht) {
  const open = button(page, 'ใส่ส่วนลด');
  if (await open.isVisible()) await open.click();
  await type(page, page.locator('flt-semantics input:focus'), String(baht));
}
export async function pickCustomer(page, name) {
  await button(page, 'ลูกค้า').click();
  await see(page, 'ค้นหาลูกค้า');
  await button(page, name).click();
  await expect.poll(() => words(page), 'the picker is closed').not.toContain('ค้นหาลูกค้า');
  await see(page, name);
}

// ── returns ──
/** Gives back one piece of the first line of the only bill. */
export async function returnOnePiece(page) {
  await goTo(page, '/returns');
  // A row of a table is no button; a finger lands on it all the same.
  const bill = page.getByRole('cell', { name: /RC01-/ });
  await bill.waitFor();
  const box = await bill.boundingBox();
  await page.mouse.click(box.x + box.width / 2, box.y + box.height / 2);
  await see(page, 'คืนเงินทั้งสิ้น');
  await page.getByRole('button', { name: '+', exact: true }).first().click();
  await button(page, /^คืน 1 รายการ/).click();
  await button(page, 'ตกลง').click();
}

// ── adding a product by photo ──
/** Puts a finger on [name], whether or not the screen calls it a button. */
async function tap(page, name) {
  const at = page
    .getByRole('button', { name, exact: true })
    .or(page.getByText(name, { exact: true }))
    .or(page.getByLabel(name, { exact: true }))
    .last();
  await at.waitFor();
  const box = await at.boundingBox();
  await page.mouse.click(box.x + box.width / 2, box.y + box.height / 2);
}
export async function openCamera(page) {
  await goTo(page, '/products');
  await button(page, 'เพิ่มสินค้า').click();
}
export async function takePhoto(page) {
  await tap(page, 'ถ่าย');
  await button(page, /^ต่อไป \(1\)/).click();
}
/** On the number pad that asks [question]. */
export async function enterNumber(page, question, number) {
  await see(page, question);
  for (const digit of String(number)) await tap(page, digit);
  await button(page, 'ต่อไป').click();
}
export const atCard = (page) => see(page, 'ดูอีกครั้ง');
export async function typeName(page, name) {
  await button(page, 'พิมพ์ชื่อ').click();
  await see(page, 'ชื่อสินค้า');
  await type(page, page.locator('flt-semantics input').last(), name);
  await button(page, 'ต่อไป').click();
  await atCard(page);
}
export async function chooseCategory(page, category) {
  await button(page, 'เลือกประเภท').click();
  await see(page, 'เลือกประเภท');
  await tap(page, category);
  await atCard(page);
}
export async function saveProduct(page) {
  await button(page, 'บันทึก').click();
  await see(page, 'เพิ่มแล้ว 1 ชิ้น');
}
