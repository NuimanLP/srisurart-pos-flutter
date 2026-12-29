import { randomUUID } from 'node:crypto';
import type { INestApplication } from '@nestjs/common';
import { getQueueToken } from '@nestjs/bullmq';
import type { Queue } from 'bullmq';
import request from 'supertest';
import type { DataSource } from 'typeorm';
import type { Redis } from 'ioredis';
import { QUEUE_SALE_POST } from '../src/queue/queue.constants.js';
import { cuttableRedis } from './support/cuttable-redis.js';
import {
  accessToken,
  createTestApp,
  resetTenant,
  seedOpenShift,
  seedProduct,
} from './support/fixture.js';

const TENANT = '7e000000-0000-4000-8000-00000000000e';

/**
 * redis-queue goes down while the shop is selling. The money writes are answered (a bug here
 * does not fail an assertion, it hangs the request until the test's own timeout), and the
 * jobs are queued when redis-queue is back.
 */
describe.each(['frozen', 'stopped'] as const)('redis-queue is %s', (how) => {
  let line: Awaited<ReturnType<typeof cuttableRedis>>;
  let app: INestApplication;
  let admin: DataSource;
  let cache: Redis;
  let token: string;
  let productId: string;
  let savedUrl: string | undefined;

  beforeAll(async () => {
    savedUrl = process.env.REDIS_QUEUE_URL;
    line = await cuttableRedis(savedUrl ?? 'redis://:dev-only-redis@127.0.0.1:6380');
    process.env.REDIS_QUEUE_URL = line.url;
    ({ app, admin, cache } = await createTestApp());
    const fixture = await resetTenant(admin, TENANT, { cache });
    productId = randomUUID();
    await seedProduct(admin, TENANT, {
      id: productId, partNo: 'Q1', name: 'q', price: 100, cost: 50, stock: 10,
    });
    await seedOpenShift(admin, TENANT, fixture.posDeviceId);
    token = accessToken({
      tenantId: TENANT, userId: fixture.userId, role: 'owner',
      deviceId: fixture.posDeviceId, deviceRole: 'pos',
    });
  });

  afterAll(async () => {
    line.mend();
    await resetTenant(admin, TENANT, { cache });
    await admin.query(`DELETE FROM tenants WHERE id = $1::uuid`, [TENANT]);
    await app.close();
    await line.close();
    if (savedUrl === undefined) delete process.env.REDIS_QUEUE_URL;
    else process.env.REDIS_QUEUE_URL = savedUrl;
  });

  const post = (path: string, body: object) =>
    request(app.getHttpServer()).post(`/api/v1${path}`)
      .set('Authorization', `Bearer ${token}`)
      .set('Idempotency-Key', randomUUID())
      .send(body);

  it('every money write is answered, and the jobs arrive afterwards', async () => {
    const queue = app.get<Queue>(getQueueToken(QUEUE_SALE_POST));
    await queue.waitUntilReady();
    const [saleId, voided, returnId] = [randomUUID(), randomUUID(), randomUUID()];
    const sale = (id: string) => ({
      id, subtotal: '100.00', discount: '0.00', total: '100.00', paymentMethod: 'เงินสด',
      items: [{ lineNo: 1, productId, partNo: 'Q1', name: 'q', qty: 1, price: '100.00' }],
    });

    line.cut(how);
    expect((await post('/sales', sale(saleId))).status).toBe(201);
    expect((await post('/sales', sale(voided))).status).toBe(201);
    expect((await post(`/sales/${voided}/void`, { reason: 'x' })).status).toBeLessThan(300);
    expect((await post('/returns', {
      id: returnId, saleId, refundMethod: 'เงินสด', reason: 'x',
      items: [{ productId, name: 'q', qty: 1, price: '100.00' }],
    })).status).toBe(201);
    expect((await post('/shifts/current/entries', { type: 'in', amount: '1.00' })).status).toBe(201);
    line.mend();

    for (const jobId of [`sale-created:${TENANT}:${saleId}`, `return-created:${TENANT}:${returnId}`]) {
      const job = await vi.waitFor(async () => {
        const found = await queue.getJob(jobId);
        expect(found, jobId).toBeDefined();
        return found!;
      }, { timeout: 10_000, interval: 100 });
      expect(job.data).toMatchObject({ tenantId: TENANT, productIds: [productId] });
      await job.remove();
    }
  }, 20_000);
});
