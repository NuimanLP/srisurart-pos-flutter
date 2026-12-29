// A new product by camera, on a tablet: the camera shows a box with a real barcode (../box.mjs), and the
// shop's AI is ../fake-ai.mjs behind the real server.
import { expect, test } from '@playwright/test';
import { execFileSync } from 'node:child_process';
import {
  atCard, chooseCategory, enrol, enterNumber, logIn, openApp, openCamera, saveProduct, see, seeStock, takePhoto, typeName,
} from '../app.mjs';
import { BARCODE, boxVideo } from '../box.mjs';
import { pg, seedShop } from '../seed.mjs';

test.use({
  // Flutter opens the camera instead of the form on Android and iOS; the browser says which.
  userAgent: 'Mozilla/5.0 (Linux; Android 15; Tablet) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/150.0.0.0 Safari/537.36',
  hasTouch: true,
  permissions: ['camera'],
  launchOptions: {
    args: [
      '--ignore-certificate-errors', '--use-fake-ui-for-media-stream', '--use-fake-device-for-media-stream',
      `--use-file-for-fake-video-capture=${boxVideo()}`,
    ],
  },
});

// Not by stopping its container: that changes the host's network, and Chromium then drops the next page load.
const fakeAi = (...command) => execFileSync('docker', ['exec', 'e2e-fake-ai-1', ...command]);

/** From the camera to the card: one photo, 450 baht, 3 pieces. */
async function photographBox(page, shop) {
  await openApp(page);
  await enrol(page, shop.posCode);
  await logIn(page, shop);
  await seeStock(page, 20);
  await openCamera(page);
  await see(page, BARCODE); // read from the live picture
  await takePhoto(page);
  await enterNumber(page, 'ขายชิ้นละเท่าไร', 450);
  await enterNumber(page, 'มีกี่ชิ้น', 3);
  await atCard(page);
  await see(page, BARCODE);
}

/** The new product as the server has it. */
const saved = (shop) =>
  pg(`SELECT part_no, name_th, category, price::float, stock FROM products WHERE tenant_id = '${shop.tid}' AND part_no NOT LIKE 'E2E-%'`);

/** The picture is stored, and nginx serves it as one a browser can show. */
async function pictureIsThere(page, shop) {
  const key = () => pg(`SELECT image_key FROM products WHERE tenant_id = '${shop.tid}' AND part_no = '${BARCODE}'`);
  await expect.poll(key).toMatch(/^[0-9a-f]{32}$/);
  const width = await page.evaluate(
    async (url) => (await createImageBitmap(await (await fetch(url)).blob())).width,
    `/img/${shop.tid}/${key()}_p.webp`,
  );
  expect(width).toBeGreaterThan(300);
}

test.only('a box in front of the camera becomes a product: code from the barcode, name from the AI', async ({ page }) => {
  const shop = seedShop();
  await photographBox(page, shop);
  await see(page, 'ผ้าเบรกหน้ากล่องแดง');
  await saveProduct(page);
  expect(saved(shop)).toBe(`${BARCODE}|ผ้าเบรกหน้ากล่องแดง|เบรก|450|3`);
  await pictureIsThere(page, shop);
});

test.only('the AI is down: the clerk is told, types the name, and the product is in', async ({ page }) => {
  const shop = seedShop();
  fakeAi('touch', '/tmp/down');
  try {
    await photographBox(page, shop);
    await see(page, 'ตอนนี้ใช้ AI ไม่ได้');
    await typeName(page, 'ผ้าเบรกพิมพ์เอง');
    await chooseCategory(page, 'เบรก');
    await saveProduct(page);
    expect(saved(shop)).toBe(`${BARCODE}|ผ้าเบรกพิมพ์เอง|เบรก|450|3`);
    await pictureIsThere(page, shop);
  } finally {
    fakeAi('rm', '/tmp/down');
  }
});
