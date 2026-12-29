// The "มีแอปพลิเคชันเวอร์ชันใหม่" notice of web/index.html: whether a till ever gets a fix
// depends on it. The real page and the real sw.js, served by a small server that can
// "release" a new build; Flutter itself is left out.
import { createServer } from 'node:http';
import { readFile } from 'node:fs/promises';
import { extname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { expect, test } from '@playwright/test';

const WEB = fileURLToPath(new URL('../web/', import.meta.url));
const TYPES = { '.html': 'text/html', '.js': 'text/javascript', '.json': 'application/json' };
const MINUTE = 60_000;

let server;
let url;
let build;

test.beforeAll(async () => {
  server = createServer(async (req, res) => {
    const path = new URL(req.url, 'http://x').pathname.slice(1) || 'index.html';
    let body;
    try {
      body = await readFile(join(WEB, path));
    } catch {
      res.writeHead(404).end();
      return;
    }
    // What `flutter build web` and deploy/version-web-build.sh make of these files.
    if (path === 'index.html') body = String(body).replace('$FLUTTER_BASE_HREF', '/');
    if (path === 'flutter_bootstrap.js') body = `window.BUILD = '${build}';`;
    if (path === 'sw.js') body = String(body).replace("'srisurart-pos-v1'", `'srisurart-pos-${build}'`);
    res.writeHead(200, {
      'content-type': TYPES[extname(path)] ?? 'application/octet-stream',
      'cache-control': 'no-cache',
    }).end(body);
  });
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  url = `http://127.0.0.1:${server.address().port}/`;
});
test.afterAll(() => server.close());

const notice = (page) => page.locator('#pwa-update-banner');
const workerIsReady = (page) =>
  expect.poll(() => page.evaluate(async () => {
    const registration = await navigator.serviceWorker.getRegistration();
    return !!navigator.serviceWorker.controller && registration.active?.state;
  })).toBe('activated');

/** A till on build `old`, its worker in charge, with something on the page a reload would lose. */
async function openTill(page) {
  build = 'old';
  await page.goto(url);
  await workerIsReady(page);
  await expect(notice(page)).toBeHidden();
  await page.evaluate(() => { window.openBill = true; });
}
const billIsStillOpen = (page) => page.evaluate(() => window.openBill === true);

test('a first visit is not told to update, and is not reloaded', async ({ page }) => {
  build = 'old';
  // What WebKit does on some first visits: the page has a controller while its very first
  // worker is still "installed". Made certain here, in both engines.
  await page.addInitScript(() => {
    const real = Object.getOwnPropertyDescriptor(ServiceWorkerContainer.prototype, 'controller').get;
    let first = null;
    const register = ServiceWorkerContainer.prototype.register;
    ServiceWorkerContainer.prototype.register = async function (...args) {
      const registration = await register.apply(this, args);
      first = registration.installing;
      return registration;
    };
    Object.defineProperty(ServiceWorkerContainer.prototype, 'controller', {
      get() { return real.call(this) ?? first; },
    });
    window.loads = Number(sessionStorage.loads = Number(sessionStorage.loads ?? 0) + 1);
  });
  await page.goto(url);
  await workerIsReady(page);
  await expect(notice(page)).toBeHidden();
  expect(await page.evaluate(() => window.loads)).toBe(1);
});

test('a release is noticed on the next reload, and only the button brings it in', async ({ page }) => {
  await openTill(page);
  build = 'new';
  await page.reload();
  await expect(notice(page)).toBeVisible();
  expect(await page.evaluate(() => window.BUILD)).toBe('old');
  await page.evaluate(() => { window.openBill = true; });
  await page.locator('#pwa-update-btn').click();
  await expect.poll(() => page.evaluate(() => window.BUILD).catch(() => 'reloading')).toBe('new');
  await expect(notice(page)).toBeHidden();
});

test('a till that is never reloaded notices a release, and keeps its bill', async ({ page }) => {
  await page.clock.install();
  await openTill(page);
  build = 'new';
  await page.clock.runFor(31 * MINUTE);
  await expect(notice(page)).toBeVisible();
  expect(await billIsStillOpen(page)).toBe(true);
});

test('a till that comes back into view looks at once', async ({ page }) => {
  await openTill(page);
  build = 'new';
  await page.evaluate(() => document.dispatchEvent(new Event('visibilitychange')));
  await expect(notice(page)).toBeVisible();
});

test('"ไว้ก่อน" keeps quiet for hours, not for ever', async ({ page }) => {
  await page.clock.install();
  await openTill(page);
  build = 'new';
  await page.clock.runFor(31 * MINUTE);
  await page.locator('#pwa-dismiss-btn').click();
  await page.clock.runFor(120 * MINUTE);
  await expect(notice(page)).toBeHidden();
  await page.clock.runFor(150 * MINUTE);
  await expect(notice(page)).toBeVisible();
});

test('a new worker that takes over by itself does not reload the page', async ({ page }) => {
  await openTill(page);
  await page.reload();
  await page.evaluate(() => { window.openBill = true; });
  build = 'new';
  const reloads = await page.evaluate(async () => {
    let asked = 0;
    navigation.addEventListener('navigate', () => { asked++; });
    const registration = await navigator.serviceWorker.getRegistration();
    const changed = new Promise((resolve) =>
      navigator.serviceWorker.addEventListener('controllerchange', resolve, { once: true }));
    registration.addEventListener('updatefound', () => {
      const worker = registration.installing;
      worker.addEventListener('statechange', () => {
        if (worker.state === 'installed') worker.postMessage({ action: 'skipWaiting' });
      });
    });
    await registration.update();
    await changed;
    // Chromium reports a reload inside location.reload(), WebKit in the task after it.
    await new Promise((resolve) => setTimeout(resolve));
    return asked;
  });
  expect(reloads).toBe(0);
  expect(await billIsStillOpen(page)).toBe(true);
});

test('planted fault', () => { expect(1).toBe(2); });
