import { BadRequestException } from '@nestjs/common';
import { invalidUuidInput } from './ids.js';

/**
 * SQLSTATEs with which Postgres refuses a VALUE: text it cannot hold (22021/22P05, a NUL),
 * too long (22001), a number too big (22003), a date it cannot read or hold (22007/22008/22009).
 * The value came with the request. 22P02 and 22012 are left out: a bad literal or a division
 * by zero is our SQL's fault and stays a loud 500 (a non-UUID id is `invalidUuidInput`'s).
 */
const REFUSED_VALUE = new Set(['22001', '22003', '22007', '22008', '22009', '22021', '22P05']);

const sqlState = (err: unknown): string | undefined => {
  const code = (err as { code?: unknown } | null)?.code;
  return typeof code === 'string' && /^[0-9A-Z]{5}$/.test(code) ? code : undefined;
};

/** Half of a surrogate pair (an emoji cut in two): text takes it, `jsonb` answers 22P02. */
const brokenEmoji = (err: unknown): boolean =>
  sqlState(err) === '22P02' && String((err as { detail?: unknown }).detail).startsWith('Unicode ');

/**
 * The one check, at the edge, for input that passed the parsers and that Postgres then
 * refused: `400` in place of a 500. `null` for every other error.
 */
export function refusedInput(err: unknown): BadRequestException | null {
  const badId = invalidUuidInput(err);
  if (badId) return badId;
  if (!REFUSED_VALUE.has(sqlState(err) ?? '') && !brokenEmoji(err)) return null;
  return new BadRequestException({
    code: 'BAD_REQUEST',
    message: 'A value in the request cannot be stored',
  });
}

/**
 * Postgres will refuse this statement every time it is sent: a data error (class 22) or a
 * broken constraint (class 23). Not 23505: two writers racing for one key can cause it, and
 * the next try then finds the other's row. Everything else (deadlock, lost connection,
 * timeout, a fault of ours) may pass, so a queued op must be kept and sent again: calling
 * one of those final would drop a sale.
 */
export function refusedForGood(err: unknown): boolean {
  const state = sqlState(err);
  return state !== undefined && state !== '23505' && /^2[23]/.test(state);
}

/**
 * `value` without NUL characters, at any depth. Postgres text cannot hold one and nobody can
 * see one, so for a write that records what already happened at the counter (a bill, a credit
 * note, a queued op) it is dropped: the sale counts, the stray character does not.
 */
export function withoutNul<T>(value: T): T {
  if (typeof value === 'string') return value.replace(/\0/g, '') as T;
  if (Array.isArray(value)) return value.map(withoutNul) as T;
  if (value !== null && typeof value === 'object') {
    return Object.fromEntries(Object.entries(value).map(([k, v]) => [k, withoutNul(v)])) as T;
  }
  return value;
}
