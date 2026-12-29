// node tool/web_budget.mjs <build/web>      (no dependencies; after deploy/version-web-build.sh)
//
// Red when
//   * a path in sw.js PRECACHE_ASSETS is not in the build. The service worker does not complain, the
//     app is just not there when the shop is offline (until #883 six of the paths were wrong);
//   * the first visit of a till, main.dart.js or the icon font grows past its budget. Sizes are gzip
//     level 5, as nginx sends them. The icon font jumps from 28 kB to 1.6 MB when tree-shaking stops.
// About 5 % above the build of 2026-12-29. Raise a number together with the reason, in the same PR.
import fs from 'node:fs';
import path from 'node:path';
import zlib from 'node:zlib';

const BUDGET = { firstVisit: 5_650_000, mainJs: 2_100_000, iconFont: 60_000 };

const dir = process.argv[2];
const file = (f) => path.join(dir, f);
const gz = (f) => zlib.gzipSync(fs.readFileSync(file(f)), { level: 5 }).length;
let red = false;
const check = (ok, message) => {
  console.log(ok ? `ok: ${message}` : `::error::${message}`);
  red ||= !ok;
};

const precache = [
  ...fs.readFileSync(file('sw.js'), 'utf8').match(/PRECACHE_ASSETS = \[([^\]]*)\]/)[1].matchAll(/'([^']+)'/g),
].map((m) => m[1]).filter((f) => f !== './');
const missing = precache.filter((f) => !fs.existsSync(file(f)));
check(missing.length === 0, `sw.js precaches ${precache.length} files, not in the build: ${missing.join(', ') || 'none'}`);

// CanvasKit is not precached, but every first visit downloads it.
const first = precache.filter((f) => !missing.includes(f))
  .concat('canvaskit/chromium/canvaskit.js', 'canvaskit/chromium/canvaskit.wasm')
  .map((f) => [gz(f), f]).sort((a, b) => b[0] - a[0]);
for (const [size, f] of first.slice(0, 6)) console.log(`${String(size).padStart(10)}  ${f}`);
const total = first.reduce((sum, [size]) => sum + size, 0);
check(total <= BUDGET.firstVisit, `first visit ${total} bytes, budget ${BUDGET.firstVisit}`);
const main = gz(precache.find((f) => /^main.*\.dart\.js$/.test(f)));
check(main <= BUDGET.mainJs, `main.dart.js ${main} bytes, budget ${BUDGET.mainJs}`);
const icons = fs.statSync(file('assets/fonts/MaterialIcons-Regular.otf')).size;
check(icons <= BUDGET.iconFont, `icon font ${icons} bytes, budget ${BUDGET.iconFont}`);
process.exit(red ? 1 : 0);
