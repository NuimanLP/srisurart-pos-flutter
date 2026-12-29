import type { Redis } from 'ioredis';
import { isAlarming, type BookDifference } from './books-check.js';

/** One hash in redis-queue, one field per shop. The worker writes it, the API's `/metrics` reads it. */
const KEY = 'pos:books-check';

interface ShopBooks {
  /** Unix seconds. */
  checkedAt: number;
  /** When an alarming difference last came, went or moved; 0 = never. */
  changedAt: number;
  differences: BookDifference[];
}

export interface BooksSummary {
  /** The shop that has waited longest; 0 when no shop was compared yet. */
  checkedAt: number;
  changedAt: number;
  /** Rows that disagree, all shops, the normal ones left out. */
  differences: number;
}

const alarming = (list: BookDifference[]) => JSON.stringify(list.filter(isAlarming));

/** Keeps tonight's result and says whether it differs from the last one (nothing before = no differences). */
export async function saveBooks(
  redis: Redis,
  tenantId: string,
  differences: BookDifference[],
  now = Math.floor(Date.now() / 1000),
): Promise<{ changed: boolean; before: BookDifference[] }> {
  const stored = await redis.hget(KEY, tenantId);
  const last = stored ? (JSON.parse(stored) as ShopBooks) : null;
  const before = last?.differences ?? [];
  const changed = alarming(before) !== alarming(differences);
  const books: ShopBooks = { checkedAt: now, changedAt: changed ? now : (last?.changedAt ?? 0), differences };
  await redis.hset(KEY, { [tenantId]: JSON.stringify(books) });
  return { changed, before };
}

/** A closed or suspended shop is not compared; its old result would look like a job that stopped. */
export async function forgetBooks(redis: Redis, tenantIds: string[]): Promise<void> {
  if (tenantIds.length > 0) await redis.hdel(KEY, ...tenantIds);
}

export async function comparedShops(redis: Redis): Promise<string[]> {
  return redis.hkeys(KEY);
}

export async function readBooks(redis: Redis): Promise<BooksSummary> {
  const shops = (await redis.hvals(KEY)).map((s) => JSON.parse(s) as ShopBooks);
  return {
    checkedAt: shops.length === 0 ? 0 : Math.min(...shops.map((s) => s.checkedAt)),
    changedAt: Math.max(0, ...shops.map((s) => s.changedAt)),
    differences: shops.flatMap((s) => s.differences.filter(isAlarming)).reduce((n, d) => n + d.count, 0),
  };
}
