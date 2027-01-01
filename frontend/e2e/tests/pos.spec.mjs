// The day of a till, in a real browser, against the real API, Postgres and nginx.
// What each test looks for on the screen is in ../app.mjs; here is what must be true in the end.
import { expect, test } from '@playwright/test';
import { execFileSync } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import {
  discount, enrol, goTo, logIn, nextBill, openApp, openShift, payCash, pickCustomer, pieces, returnOnePiece,
  scan, see, seeProducts, seeSold, seeStock, startTill, tryToPay, words, button,
} from '../app.mjs';
import { pg, sales, seedShop, stock } from '../seed.mjs';

const docker = (...args) => execFileSync('docker', args);
const APIS = ['e2e-api-1-1', 'e2e-api-2-1', 'e2e-api-3-1'];

/** The server does not answer GET /[list] until release() is called. */
async function hold(page, list) {
  const held = { asked: 0, release: () => {} };
  const gate = new Promise((resolve) => { held.release = resolve; });
  await page.route((url) => url.pathname === `/api/v1/${list}`, async (route) => {
    held.asked++;
    await gate;
    await route.continue().catch(() => {});
  });
  return held;
}

test('a cash sale: one bill, its total and the stock are on the server @webkit', async ({ page }) => {
  const shop = seedShop();
  await startTill(page, shop);
  await scan(page, 'E2E-100');
  await scan(page, 'E2E-100');
  await expect.poll(() => pieces(page)).toBe(2);
  await payCash(page);
  await seeSold(page);
  await nextBill(page);
  expect(sales(shop)).toBe('1|200');
  expect(stock(shop, 'E2E-100')).toBe(18);
});

test('one piece of a discounted bill comes back: the refund carries its part of the discount', async ({ page }) => {
  const shop = seedShop();
  await startTill(page, shop);
  for (const part of ['E2E-100', 'E2E-100', 'E2E-250']) await scan(page, part);
  await expect.poll(() => pieces(page)).toBe(3);
  await discount(page, 50);
  await see(page, /฿400/);
  await payCash(page);
  await seeSold(page);
  await nextBill(page);
  await returnOnePiece(page);
  await expect
    .poll(() => pg(`SELECT count(*), coalesce(sum(refund_total), 0) FROM returns WHERE tenant_id = '${shop.tid}'`))
    .toBe('1|88.89');
  expect(stock(shop, 'E2E-100')).toBe(19);
});

test('an unknown barcode is said out loud and does not reach the bill', async ({ page }) => {
  const shop = seedShop();
  await startTill(page, shop);
  await scan(page, 'E2E-100');
  await scan(page, 'NOPE-999');
  await see(page, /ไม่พบรหัส: NOPE-999/);
  await button(page, 'ตกลง').click();
  await expect.poll(() => pieces(page)).toBe(1);
  await payCash(page);
  await seeSold(page);
  await nextBill(page);
  expect(sales(shop)).toBe('1|100');
});

test('the server stops: the till says so, sells on, and the bill arrives exactly once @webkit', async ({ page }) => {
  const shop = seedShop();
  await startTill(page, shop);
  docker('stop', '-t', '5', ...APIS);
  try {
    await see(page, /ออฟไลน์/, 45_000);
    await scan(page, 'E2E-100');
    await payCash(page);
    await seeSold(page, 60_000);
  } finally {
    docker('start', ...APIS);
  }
  await expect.poll(() => sales(shop), { timeout: 90_000, intervals: [1000] }).toBe('1|100');
  await page.reload(); // a second start of the app must not send it again
  await seeStock(page, 19, 60_000);
  await page.waitForTimeout(8000);
  expect(sales(shop)).toBe('1|100');
  expect(stock(shop, 'E2E-100')).toBe(19);
});

test('a second tab is locked out; a piece somebody else took is not sold again', async ({ page, context }) => {
  const shop = seedShop();
  await startTill(page, shop);
  const second = await context.newPage();
  await second.goto('/');
  await expect(second.locator('#pwa-lock-screen')).toBeVisible();
  await second.close();
  await scan(page, 'E2E-100');
  await expect.poll(() => pieces(page)).toBe(1);
  pg(`UPDATE products SET stock = 0, updated_at = now() WHERE tenant_id = '${shop.tid}' AND part_no = 'E2E-100'`);
  await payCash(page);
  await see(page, /สต็อกไม่พอ/);
  expect(sales(shop)).toBe('0|0');
});

test.describe('the first visit, before the service worker holds the files', () => {
  test.use({ serviceWorkers: 'block' }); // it could answer the second try, and the route would not see that
  test('the program file fails to load once: the till opens all the same', async ({ page }) => {
    let asked = 0;
    await page.route('**/main.*.dart.js', (route) => (asked++ === 0 ? route.abort() : route.fallback()));
    await openApp(page);
    expect(asked).toBe(2);
  });

  for (const file of ['canvaskit.js', 'canvaskit.wasm']) {
    test(`${file} does not load: the clerk is told, and ลองใหม่ opens the till`, async ({ page }) => {
      const failure = page.locator('#pwa-load-failed');
      let loads = 0;
      page.on('framenavigated', () => { loads++; });
      await page.route(`**/${file}`, (route) => route.abort());
      await page.goto('/');
      await expect(failure).toBeVisible();
      await page.waitForTimeout(3000);
      expect(loads, 'reloaded by itself').toBe(1);
      await page.unroute(`**/${file}`);
      await failure.getByRole('button', { name: 'ลองใหม่' }).click();
      await expect(page.locator('flt-semantics-placeholder')).toBeAttached();
      await expect(failure).toBeHidden();
    });
  }

  test('a promise that fails while CanvasKit is on its way is not taken for it', async ({ page }) => {
    let arrive;
    const gate = new Promise((resolve) => { arrive = resolve; });
    await page.route('**/canvaskit.wasm', async (route) => {
      await gate;
      await route.continue();
    });
    const asked = page.waitForRequest('**/canvaskit.wasm');
    await page.goto('/');
    await asked;
    await page.evaluate(() => { Promise.reject(new TypeError('Failed to fetch')); });
    await page.waitForTimeout(1000);
    await expect(page.locator('#pwa-load-failed')).toBeHidden();
    arrive();
    await expect(page.locator('flt-semantics-placeholder')).toBeAttached();
    await expect(page.locator('#pwa-load-failed')).toBeHidden();
  });
});

test('a new release: the open till is asked first, then runs it', async ({ page, browserName }) => {
  test.skip(!process.env.E2E_OLD_WEB, 'needs the web files of the live release');
  const served = process.env.E2E_WEB_DIR;
  const release = (dir) => {
    // nginx has the folder itself mounted: change what is in it, never the folder.
    for (const f of fs.readdirSync(served)) fs.rmSync(path.join(served, f), { recursive: true, force: true });
    fs.cpSync(dir, served, { recursive: true });
  };
  const running = () =>
    page
      .evaluate(() => performance.getEntriesByType('resource').map((e) => /main\.\w+\.dart\.js/.exec(e.name)?.[0]).find(Boolean))
      .catch(() => 'reloading');
  const shop = seedShop();
  release(process.env.E2E_OLD_WEB);
  try {
    await openApp(page);
    await expect.poll(() => page.evaluate(() => !!navigator.serviceWorker.controller)).toBe(true);
    const before = await running();
    release(process.env.E2E_NEW_WEB);
    await page.reload();
    if (browserName === 'webkit') await page.evaluate(async () => (await navigator.serviceWorker.getRegistration()).update());
    await expect(page.locator('#pwa-update-btn')).toBeVisible({ timeout: 45_000 });
    expect(await running(), 'swapped without asking').toBe(before);
    await page.locator('#pwa-update-btn').click();
    await expect.poll(running, { timeout: 45_000 }).not.toBe(before);
    await startTill(page, shop);
    await scan(page, 'E2E-100');
    await payCash(page);
    await seeSold(page);
    await expect.poll(() => sales(shop)).toBe('1|100');
  } finally {
    release(process.env.E2E_NEW_WEB);
  }
});

test.describe('the server answers late or badly', () => {
  // WebKit shows page.route() nothing of a page that a service worker controls.
  test.use({ serviceWorkers: 'block' });

  test('a price changed on the server is never sold at the old one @webkit', async ({ page }) => {
    const shop = seedShop();
    await startTill(page, shop);
    pg(`UPDATE products SET price = 150, updated_at = now() WHERE tenant_id = '${shop.tid}' AND part_no = 'E2E-100'`);
    const products = await hold(page, 'products');
    await page.reload();
    await seeStock(page, 20);
    await expect.poll(() => products.asked).toBeGreaterThan(0);
    await scan(page, 'E2E-100');
    await expect.poll(() => pieces(page)).toBe(1);
    await tryToPay(page);
    expect(sales(shop), 'paid before the price was checked').toBe('0|0');
    products.release();
    await see(page, /฿150/);
    await payCash(page);
    await expect.poll(() => sales(shop)).toBe('1|150');
  });

  test('a scan that waits for the server stays with its bill', async ({ page }) => {
    const shop = seedShop();
    await startTill(page, shop);
    pg(`INSERT INTO products (tenant_id, id, part_no, name, name_th, category, brand, price, cost, stock)
        VALUES ('${shop.tid}', gen_random_uuid(), 'E2E-NEW', 'new', 'ของใหม่ทดสอบ', 'เบรก', 'E2E', 70, 30, 5)`);
    const products = await hold(page, 'products');
    await page.reload();
    await seeStock(page, 20);
    await expect.poll(() => products.asked).toBeGreaterThan(0);
    await scan(page, 'E2E-250');
    await scan(page, 'E2E-NEW'); // unknown here until the server answers
    await tryToPay(page);
    expect(sales(shop), 'paid while a scanned part was still being looked up').toBe('0|0');
    products.release();
    await expect.poll(() => pieces(page), 'the waiting scan lands on this bill').toBe(2);
    await payCash(page);
    await seeSold(page);
    await nextBill(page);
    await page.waitForTimeout(2000);
    expect(await pieces(page), 'a scan came over to the next bill').toBe(0);
    expect(sales(shop)).toBe('1|320');
  });

  test('the chosen customer stays on the bill when the lists arrive late', async ({ page }) => {
    const shop = seedShop();
    await startTill(page, shop);
    const held = [await hold(page, 'customers'), await hold(page, 'mechanics')];
    await page.reload();
    await seeStock(page, 20);
    await expect.poll(() => held[0].asked).toBeGreaterThan(0);
    await scan(page, 'E2E-100');
    await pickCustomer(page, 'ลูกค้าทดสอบ');
    for (const list of held) list.release();
    await page.waitForTimeout(3000);
    await see(page, /ลูกค้าทดสอบ/);
    await payCash(page);
    await seeSold(page);
    expect(
      pg(`SELECT c.name_th FROM sales s JOIN customers c ON c.tenant_id = s.tenant_id AND c.id = s.customer_id
           WHERE s.tenant_id = '${shop.tid}'`),
    ).toBe('ลูกค้าทดสอบ');
  });

  test('a 429 in the middle of the first catalogue: every product arrives', async ({ page }) => {
    const shop = seedShop({ filler: 998 }); // 1,000 products, 200 a page
    let asked = 0;
    await page.route(/\/api\/v1\/products\?/, (route) =>
      ++asked === 3
        ? route.fulfill({
            status: 429,
            headers: { 'retry-after': '1' },
            contentType: 'application/json',
            body: '{"error":{"code":"RATE_LIMITED","message":"x"}}',
          })
        : route.continue());
    await openApp(page);
    await enrol(page, shop.posCode);
    await logIn(page, shop);
    await expect.poll(() => asked).toBeGreaterThanOrEqual(3);
    // Soon: the pull waits and asks again, or the next one goes on from there. Not minutes later.
    await expect.poll(() => asked, { timeout: 15_000 }).toBeGreaterThanOrEqual(6);
    await page.waitForTimeout(5000);
    await goTo(page, '/products');
    await seeProducts(page, 1000);
  });

  test('a product list that did not load is not shown as "no such product"', async ({ page }) => {
    const shop = seedShop();
    let answered = 0;
    const products = /\/api\/v1\/products(\?|$)/;
    await page.route(products, (route) => {
      answered++;
      return route.fulfill({ status: 502, contentType: 'text/html', body: '<html>502 Bad Gateway</html>' });
    });
    await openApp(page);
    await enrol(page, shop.posCode);
    await logIn(page, shop);
    await expect.poll(() => answered).toBeGreaterThan(0);
    await see(page, /ยังไม่มีสินค้า/);
    await see(page, /โหลดรายการสินค้าไม่สำเร็จ/);
    await page.waitForTimeout(3000);
    expect(await words(page)).not.toMatch(/ไม่พบสินค้า/);
    await page.unroute(products);
    await button(page, 'ลองใหม่อีกครั้ง').click();
    await seeStock(page, 20);
  });

  test("nginx's error page is never shown to the clerk", async ({ page }) => {
    const shop = seedShop();
    const html = '<html>\r\n<head><title>502 Bad Gateway</title></head>\r\n<body><center><h1>502 Bad Gateway</h1></center><hr><center>nginx</center></body></html>';
    const answered = new Set();
    const broken = (route) => {
      answered.add(new URL(route.request().url()).pathname);
      return route.fulfill({ status: 502, contentType: 'text/html', body: html });
    };
    const notShown = async () => expect(await words(page)).not.toMatch(/<html|<\/|nginx|Bad Gateway/i);

    await openApp(page);
    await enrol(page, shop.posCode);
    const login = '**/api/v1/auth/token';
    await page.route(login, broken);
    await logIn(page, shop);
    await see(page, /เชื่อมต่อ/); // said in words, and not in nginx's
    await notShown();
    await page.unroute(login);

    await page.route(/\/api\/v1\/(?!auth\/)/, broken);
    await button(page, 'เข้าสู่ระบบ').click();
    await see(page, /ยังไม่มีสินค้า/);
    for (const screen of ['/products', '/customers', '/bills']) {
      await goTo(page, screen);
      await page.waitForTimeout(1500);
      await notShown();
    }
    // Here the page was once shown whole (#885).
    await openShift(page);
    await see(page, /เชื่อมต่อ|Bad Gateway/);
    await notShown();
    expect([...answered]).toContain('/api/v1/products');
  });
});
