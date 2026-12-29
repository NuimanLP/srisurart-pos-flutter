// Runs a real service worker file against stub caches and a stub network, and
// prints what the page got as JSON.  node sw_harness.mjs <sw.js> < [[step, ...], ...]
//   ['install'] · ['down'] · ['up'] · ['get' | 'head' | 'navigate', url]
import fs from 'node:fs';
import vm from 'node:vm';

const origin = 'https://shop.test';
const on = {};
let up = true;
const stores = new Map();
const key = (r) => new URL(r.url ?? r, `${origin}/`).href;
const answer = (from, status) => ({ from, status, type: 'basic', clone() { return this; } });

class Store {
  entries = new Map();
  async add(r) { this.entries.set(key(r), answer('cache', 200)); }
  async put(r) { this.entries.set(key(r), answer('cache', 200)); }
  async match(r) { return this.entries.get(key(r)); }
}
const caches = {
  async open(n) { if (!stores.has(n)) stores.set(n, new Store()); return stores.get(n); },
  async keys() { return [...stores.keys()]; },
  async delete(n) { return stores.delete(n); },
  async match(r) { for (const s of stores.values()) { const hit = await s.match(r); if (hit) return hit; } },
};
const network = async () => { if (!up) throw new TypeError('Failed to fetch'); return answer('network', 200); };
const self = {
  location: new URL(`${origin}/sw.js`),
  addEventListener: (type, f) => (on[type] = f),
  clients: { claim: async () => {} },
  skipWaiting() {},
};
vm.runInNewContext(fs.readFileSync(process.argv[2], 'utf8'), {
  self, caches, fetch: network, URL, Promise, console: { log() {}, warn() {} },
});

const waited = async (handler) => { let p; handler({ waitUntil: (x) => (p = x) }); await p; };
const got = [];
for (const [step, url] of JSON.parse(fs.readFileSync(0, 'utf8'))) {
  if (step === 'install') { await waited(on.install); await waited(on.activate); continue; }
  if (step === 'up' || step === 'down') { up = step === 'up'; continue; }
  const request = { url: new URL(url, `${origin}/`).href, method: step === 'head' ? 'HEAD' : 'GET', mode: step === 'navigate' ? 'navigate' : 'cors' };
  let reply;
  on.fetch({ request, respondWith: (p) => (reply = p) });
  // No respondWith: the browser asks the network itself.
  try { got.push((await (reply ?? network()))?.from ?? 'failed'); } catch { got.push('failed'); }
  await new Promise((r) => setTimeout(r, 0));
}
console.log(JSON.stringify({ got, cached: [...stores.values()].flatMap((s) => [...s.entries.keys()]) }));
