// Shop traffic for deploy-rehearsal.sh. Runs inside api-1 (`node --input-type=module -`), so it talks
// to the API over the container's own loopback, the one address the platform plane accepts.
//   seed — a shop with the synthetic history, an owner who has chosen a password, an enrolled till with
//          an open shift; prints the till's device token as the last line
//   sell — that owner logs in on that till ($DEVICE_TOKEN) and sells one part for cash
import { randomUUID } from 'node:crypto';
import { readFileSync } from 'node:fs';

const API = 'http://127.0.0.1:3000/api/v1';
const { PLATFORM_PASSWORD, OWNER_PASSWORD, DEVICE_TOKEN, ACTION } = process.env;
const OWNER = 'rehearsal-owner';

async function call(method, path, token, body) {
  const res = await fetch(API + path, {
    method,
    headers: {
      'content-type': 'application/json',
      'idempotency-key': randomUUID(),
      ...(token ? { authorization: `Bearer ${token}` } : {}),
    },
    body: body === undefined ? undefined : typeof body === 'string' ? body : JSON.stringify(body),
  });
  const text = await res.text();
  if (!res.ok) throw new Error(`${method} ${path}: HTTP ${res.status} ${text.slice(0, 300)}`);
  return JSON.parse(text).data;
}

const login = async (deviceToken) =>
  (await call('POST', '/auth/token', null, { username: OWNER, password: OWNER_PASSWORD, deviceToken })).accessToken;

if (ACTION === 'seed') {
  const { token } = await call('POST', '/platform/auth/token', null, {
    username: 'rehearsal',
    password: PLATFORM_PASSWORD,
  });
  const created = await call('POST', '/platform/tenants', token, {
    code: 'rehearsal',
    shopName: 'Rehearsal',
    ownerUsername: OWNER,
    ownerDisplayName: 'Owner',
    plan: 'demo',
  });
  const id = created.tenantId;
  const job = await call('POST', `/platform/tenants/${id}/import`, token, readFileSync('/tmp/snapshot.json', 'utf8'));
  let state;
  for (let i = 0; i < 60; i++) {
    await new Promise((done) => setTimeout(done, 1000));
    state = await call('GET', `/platform/tenants/${id}/import/${job.jobId}`, token);
    if (['succeeded', 'failed'].includes(state.status)) break;
  }
  if (state.status !== 'succeeded') throw new Error(`import: ${JSON.stringify(state).slice(0, 300)}`);
  const first = await call('POST', '/auth/token', null, { username: OWNER, password: created.tempPassword });
  await call('POST', '/auth/change-password', first.passwordChangeToken, { newPassword: OWNER_PASSWORD });
  const { deviceToken } = await call('POST', '/auth/device', null, { code: created.enrolCode });
  const till = await login(deviceToken);
  await call('POST', '/shifts/open', till, { id: randomUUID(), startingCash: '1000.00' });
  console.log(deviceToken);
} else if (ACTION === 'sell') {
  const accessToken = await login(DEVICE_TOKEN);
  const products = await call('GET', '/products?limit=200', accessToken);
  const list = Array.isArray(products) ? products : products.items;
  const part = list.find((p) => p.stock > 0 && Number(p.price) > 0);
  const price = Number(part.price).toFixed(2);
  await call('POST', '/sales', accessToken, {
    id: randomUUID(),
    subtotal: price,
    discount: '0.00',
    total: price,
    paymentMethod: 'เงินสด',
    items: [{ lineNo: 1, productId: part.id, name: part.name, qty: 1, price }],
  });
  console.log(`sold ${price}`);
} else {
  throw new Error(`unknown ACTION ${ACTION}`);
}
