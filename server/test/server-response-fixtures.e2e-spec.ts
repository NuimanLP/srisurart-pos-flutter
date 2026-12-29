import { readdirSync, readFileSync } from 'node:fs';
import { basename, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import type { INestApplication } from '@nestjs/common';
import type { Redis } from 'ioredis';
import request from 'supertest';
import type { DataSource } from 'typeorm';
import { accessToken, createTestApp, resetTenant } from './support/fixture.js';

/**
 * Server → client: what a row of a list looks like. `docs/Backend_design/fixtures/
 * server-responses/<list>.json` is one row with every field filled in. Here it is put into
 * Postgres and must come back exactly like that; the till's half
 * (`frontend/test/contract/server_responses_contract_test.dart`) checks that every field of
 * it is read. So a field that is renamed, added or sent as another type is red on one side
 * until both agree.
 */
const DIR = join(
  fileURLToPath(new URL('.', import.meta.url)),
  '../../docs/Backend_design/fixtures/server-responses',
);
const TENANT = 'c8c8c8c8-0000-4c8c-8c8c-c8c8c8c8c8c8';
const columnOf = (field: string) =>
  field.replace(/TH$/, 'Th').replace(/[A-Z]/g, (c) => `_${c.toLowerCase()}`);

describe('a list answers with the row the till was tested with', () => {
  let app: INestApplication;
  let admin: DataSource;
  let cache: Redis;
  let token: string;

  beforeAll(async () => {
    ({ app, admin, cache } = await createTestApp());
    const { userId } = await resetTenant(admin, TENANT, { cache });
    token = accessToken({ tenantId: TENANT, userId, role: 'owner' });
  });
  afterAll(async () => {
    await resetTenant(admin, TENANT, { cache });
    await app.close();
  });

  it.each(readdirSync(DIR).map((f) => basename(f, '.json')))('GET /%s', async (list) => {
    const row = JSON.parse(readFileSync(join(DIR, `${list}.json`), 'utf8')) as Record<string, unknown>;
    const fields = Object.keys(row);
    await admin.query(
      `INSERT INTO ${list} (tenant_id, ${fields.map(columnOf).join(', ')})
            VALUES ($1::uuid, ${fields.map((_, i) => `$${i + 2}`).join(', ')})`,
      [TENANT, ...fields.map((f) => row[f])],
    );
    const res = await request(app.getHttpServer())
      .get(`/api/v1/${list}`)
      .query({ updatedSince: '1970-01-01T00:00:00.000Z', limit: 200 })
      .set('Authorization', `Bearer ${token}`);
    expect(res.status).toBe(200);
    expect(res.body.data).toEqual([row]);
  });
});
