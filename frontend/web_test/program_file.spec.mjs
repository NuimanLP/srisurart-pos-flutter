// The app's program file does not arrive when the till is opened (web/index.html, retryProgramFiles).
// The real page and the real sw.js; Flutter's loader is played by three lines that do what it does:
// put one script tag into the page and never look at it again.
import { createServer } from 'node:http';
import { readFile } from 'node:fs/promises';
import { fileURLToPath } from 'node:url';
import { expect, test } from '@playwright/test';

const WEB = fileURLToPath(new URL('../web/', import.meta.url));
const FILES = {
  'flutter_bootstrap.js': `const s = document.createElement('script'); s.src = 'main.abc123.dart.js'; document.head.append(s);`,
  'main.abc123.dart.js': `window.starts = (window.starts ?? 0) + 1;`,
};

let server;
let url;
let broken; // this file is answered with a cut connection

test.beforeAll(async () => {
  server = createServer(async (req, res) => {
    const path = new URL(req.url, 'http://x').pathname.slice(1) || 'index.html';
    if (path === broken) { req.socket.destroy(); return; }
    let body = FILES[path];
    try {
      body ??= String(await readFile(WEB + path)).replace('$FLUTTER_BASE_HREF', '/');
    } catch {
      res.writeHead(404).end();
      return;
    }
    res.writeHead(200, { 'content-type': path.endsWith('.html') ? 'text/html' : 'text/javascript' }).end(body);
  });
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  url = `http://127.0.0.1:${server.address().port}/`;
});
test.afterAll(() => server.close());

const failure = (page) => page.getByRole('alert');
const starts = (page) => page.evaluate(() => window.starts ?? 0);

for (const file of Object.keys(FILES)) {
  test(`${file} fails once: the app opens all the same, once`, async ({ page }) => {
    broken = undefined;
    let asked = 0;
    await page.route(`**/${file}`, (route) => (asked++ === 0 ? route.abort() : route.fallback()));
    await page.goto(url);
    await expect.poll(() => starts(page)).toBe(1);
    await expect(failure(page)).toBeHidden();
  });

  test(`${file} never arrives: the clerk is told, and nothing reloads by itself`, async ({ page }) => {
    broken = file;
    let loads = 0;
    page.on('framenavigated', () => { loads++; });
    await page.goto(url);
    await page.evaluate(() => localStorage.setItem('kept', 'yes'));
    await expect(failure(page)).toBeVisible({ timeout: 15_000 });
    await page.waitForTimeout(3000);
    expect(loads).toBe(1);
    expect(await starts(page)).toBe(0);
    broken = undefined;
    await failure(page).getByRole('button', { name: 'ลองใหม่' }).click();
    await expect.poll(() => starts(page).catch(() => 'reloading')).toBe(1);
    await expect(failure(page)).toBeHidden();
    expect(await page.evaluate(() => localStorage.getItem('kept'))).toBe('yes');
  });
}
