// A small shop of its own for every test, written straight into Postgres (as its owner, past RLS): no
// cleanup, nothing shared, and no login or enrolment spent on preparing it.
import { execFileSync } from 'node:child_process';
import crypto from 'node:crypto';

export const pg = (sql) =>
  execFileSync(
    'docker',
    ['exec', '-i', 'e2e-postgres-1', 'psql', '-q', '-v', 'ON_ERROR_STOP=1', '-U', 'postgres', '-d', 'pos', '-At', '-F', '|'],
    { input: sql },
  ).toString().trim();

const code = () => crypto.randomBytes(4).toString('hex').toUpperCase();
const sha256 = (s) => crypto.createHash('sha256').update(s).digest('hex');

// One password for the whole run, invented here; the API's own argon2 hashes it.
let owner;
function password() {
  if (owner) return owner;
  const pw = `T${crypto.randomBytes(9).toString('hex')}`;
  const hash = execFileSync('docker', [
    'exec', '-e', `P=${pw}`, 'e2e-api-1-1', 'node', '--input-type=module', '-e',
    `import * as a from 'argon2';
     console.log(await a.hash(process.env.P, { type: a.argon2id, memoryCost: 65536, timeCost: 3, parallelism: 1 }))`,
  ]).toString().trim();
  return (owner = { pw, hash });
}

/** E2E-100 costs 100 baht, E2E-250 costs 250, 20 of each. [filler]: that many more products. */
export function seedShop({ filler = 0 } = {}) {
  const { pw, hash } = password();
  const tid = crypto.randomUUID();
  const tag = `e2e${code().toLowerCase()}`;
  const user = `owner_${tag}`;
  const posCode = code();
  pg(`BEGIN;
    INSERT INTO tenants (id, code, shop_name, shop_name_en, plan, status)
      VALUES ('${tid}', '${tag}', 'ร้านทดสอบ', 'E2E', 'basic', 'active');
    INSERT INTO users (tenant_id, id, username, password_hash, display_name, role)
      VALUES ('${tid}', gen_random_uuid(), '${user}', '${hash}', 'Owner', 'owner');
    INSERT INTO devices (tenant_id, id, label, device_no, role, enrol_code_hash, enrol_expires_at)
      VALUES ('${tid}', gen_random_uuid(), 'POS', 1, 'pos', '${sha256(posCode)}', now() + interval '1 hour');
    INSERT INTO settings (tenant_id, shop_name, shop_name_en) VALUES ('${tid}', 'ร้านทดสอบ', 'E2E');
    INSERT INTO categories (tenant_id, name, position) VALUES ('${tid}', 'เบรก', 0);
    INSERT INTO customers (tenant_id, id, code, name, name_th, phone)
      VALUES ('${tid}', gen_random_uuid(), 'C-1', 'Test', 'ลูกค้าทดสอบ', '0800000000');
    INSERT INTO products (tenant_id, id, part_no, name, name_th, category, brand, price, cost, stock) VALUES
      ('${tid}', gen_random_uuid(), 'E2E-100', 'E2E-100', 'ผ้าเบรกทดสอบ', 'เบรก', 'E2E', 100, 50, 20),
      ('${tid}', gen_random_uuid(), 'E2E-250', 'E2E-250', 'กรองน้ำมันทดสอบ', 'เบรก', 'E2E', 250, 125, 20);
    INSERT INTO products (tenant_id, id, part_no, name, name_th, category, brand, price, cost, stock)
      SELECT '${tid}', gen_random_uuid(), 'ZZ-' || i, 'Filler ' || i, 'อะไหล่เติม ' || i, 'เบรก', 'E2E', 10, 5, 1
        FROM generate_series(1, ${filler}) i;
    COMMIT;`);
  return { tid, user, pw, posCode };
}

/** The bills the server has: "count|sum". */
export const sales = (shop) => pg(`SELECT count(*), coalesce(sum(total), 0)::float FROM sales WHERE tenant_id = '${shop.tid}'`);
export const stock = (shop, part) => Number(pg(`SELECT stock FROM products WHERE tenant_id = '${shop.tid}' AND part_no = '${part}'`));
// probe
