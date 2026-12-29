import type { ModuleRef } from '@nestjs/core';
import { getQueueToken } from '@nestjs/bullmq';
import type { Redis } from 'ioredis';
import { afterEach, describe, expect, it, vi } from 'vitest';
import { ALL_QUEUES } from '../queue/queue.constants.js';
import { MetricsService } from './metrics.service.js';
import { RuntimeMetricsService } from './runtime-metrics.service.js';

const POOL = { inUse: 1, idle: 4, waiting: 0, max: 5 };

/** A ModuleRef whose queues answer `getJobCounts` with `counts(name)`. */
function fakeModuleRef(counts: (name: string) => Promise<Record<string, number>>) {
  const tokens = new Map<string | symbol, unknown>(
    ALL_QUEUES.map((name) => [
      getQueueToken(name),
      { name, getJobCounts: vi.fn(() => counts(name)) },
    ]),
  );
  const get = vi.fn((token: string | symbol) => tokens.get(token));
  return { moduleRef: { get } as unknown as ModuleRef, get, tokens };
}

/** How many times queue `name` has been asked for its counts. */
function callsOf(tokens: Map<string | symbol, unknown>, name: string): number {
  return (tokens.get(getQueueToken(name)) as { getJobCounts: ReturnType<typeof vi.fn> })
    .getJobCounts.mock.calls.length;
}

function start(
  counts: (name: string) => Promise<Record<string, number>>,
  shops: () => string[] = () => [],
) {
  const metrics = new MetricsService();
  const ref = fakeModuleRef(counts);
  const redis = { hvals: async () => shops() } as unknown as Redis;
  new RuntimeMetricsService(metrics, () => POOL, ref.moduleRef, redis).onModuleInit();
  return { metrics, ...ref };
}

describe('RuntimeMetricsService', () => {
  afterEach(() => {
    vi.useRealTimers();
  });

  it('feeds the pool reader to the pool gauges', async () => {
    const { metrics } = start(async () => ({}));
    const text = await metrics.metrics();
    expect(text).toContain('pos_db_pool_connections{state="idle"} 4');
    expect(text).toContain('pos_db_pool_max_connections 5');
  });

  it('reports the shop compared longest ago, the latest change, and no sample when Redis is silent', async () => {
    const books = (checkedAt: number, changedAt: number, check: string, count: number) =>
      JSON.stringify({ checkedAt, changedAt, differences: [{ check, count, off: '1.00' }] });
    const values = (text: string) => text.match(/^pos_books_\S+ \d+$/gm) ?? [];

    // 21 = a shift closed without a count: normal, not counted.
    let shops = () => [books(100, 0, '13 tab', 2), books(200, 150, '21 shift', 5)];
    const { metrics } = start(async () => ({}), () => shops());
    expect(values(await metrics.metrics())).toEqual([
      'pos_books_checked_timestamp_seconds 100',
      'pos_books_changed_timestamp_seconds 150',
      'pos_books_differences 2',
    ]);
    shops = () => [];
    expect(values(await metrics.metrics())).toContain('pos_books_checked_timestamp_seconds 0');
    shops = () => {
      throw new Error('Command timed out');
    };
    expect(values(await metrics.metrics())).toEqual([]);
  });

  it('looks up every queue non-strictly and reads the four states from each', async () => {
    const { metrics, get, tokens } = start(async (name) => ({
      waiting: name.length,
      active: 0,
      delayed: 0,
      failed: 0,
    }));
    expect(get).toHaveBeenCalledTimes(ALL_QUEUES.length);
    for (const name of ALL_QUEUES) {
      expect(get).toHaveBeenCalledWith(getQueueToken(name), { strict: false });
    }

    const text = await metrics.metrics();
    for (const name of ALL_QUEUES) {
      expect(text).toContain(`pos_queue_jobs{queue="${name}",state="waiting"} ${name.length}`);
      const queue = tokens.get(getQueueToken(name)) as { getJobCounts: ReturnType<typeof vi.fn> };
      expect(queue.getJobCounts).toHaveBeenCalledWith('waiting', 'active', 'delayed', 'failed');
    }
  });

  it('drops the queue samples when any one queue read fails', async () => {
    const { metrics } = start(async (name) => {
      if (name === ALL_QUEUES[0]) throw new Error('NOAUTH');
      return { waiting: 1 };
    });
    expect(await metrics.metrics()).not.toMatch(/^pos_queue_jobs\{/m);
  });

  it('wraps a non-Error rejection and still drops the samples', async () => {
    const { metrics } = start(() => Promise.reject('boom'));
    expect(await metrics.metrics()).not.toMatch(/^pos_queue_jobs\{/m);
  });

  it('gives up on a queue read after 1s so a silent redis-queue cannot hang the scrape', async () => {
    vi.useFakeTimers();
    // maxRetriesPerRequest: null — a command against an unreachable Redis never settles.
    const { metrics } = start(() => new Promise(() => {}));
    const scrape = metrics.metrics();
    await vi.advanceTimersByTimeAsync(1000);
    const text = await scrape;
    expect(text).not.toMatch(/^pos_queue_jobs\{/m);
    expect(text).toContain('pos_db_pool_max_connections 5');
  });

  it('does not issue a new queue read while the previous one is still pending (#597 follow-up)', async () => {
    vi.useFakeTimers();
    // A silent redis-queue (maxRetriesPerRequest: null): the command never settles.
    const { metrics, tokens } = start(() => new Promise(() => {}));

    for (let i = 0; i < 3; i++) {
      const scrape = metrics.metrics();
      await vi.advanceTimersByTimeAsync(1000);
      const text = await scrape;
      expect(text).not.toMatch(/^pos_queue_jobs\{/m);
      expect(text).toContain('pos_db_pool_max_connections 5');
    }
    for (const name of ALL_QUEUES) expect(callsOf(tokens, name)).toBe(1);
  });

  it('starts a fresh queue read once the pending one settles', async () => {
    vi.useFakeTimers();
    const resolvers: Array<() => void> = [];
    const { metrics, tokens } = start(
      () => new Promise((resolve) => resolvers.push(() => resolve({ waiting: 3 }))),
    );

    const first = metrics.metrics();
    await vi.advanceTimersByTimeAsync(1000);
    expect(await first).not.toMatch(/^pos_queue_jobs\{/m);

    resolvers.splice(0).forEach((r) => r());
    await vi.advanceTimersByTimeAsync(0);

    const second = metrics.metrics();
    await vi.advanceTimersByTimeAsync(0);
    for (const name of ALL_QUEUES) expect(callsOf(tokens, name)).toBe(2);
    resolvers.splice(0).forEach((r) => r());
    const text = await second;
    expect(text).toContain(`pos_queue_jobs{queue="${ALL_QUEUES[0]}",state="waiting"} 3`);
  });

  it('keeps the guard until every queue settles, not just the first rejection', async () => {
    vi.useFakeTimers();
    const hung: Array<() => void> = [];
    const { metrics, tokens } = start((name) =>
      name === ALL_QUEUES[0]
        ? Promise.reject(new Error('NOAUTH'))
        : new Promise((resolve) => hung.push(() => resolve({}))),
    );

    expect(await metrics.metrics()).not.toMatch(/^pos_queue_jobs\{/m);
    expect(await metrics.metrics()).not.toMatch(/^pos_queue_jobs\{/m);
    for (const name of ALL_QUEUES) expect(callsOf(tokens, name)).toBe(1);

    hung.splice(0).forEach((r) => r());
    await vi.advanceTimersByTimeAsync(0);
    await metrics.metrics();
    for (const name of ALL_QUEUES) expect(callsOf(tokens, name)).toBe(2);
  });
});
