import { describe, expect, it } from 'vitest';
import { refusedForGood, refusedInput, withoutNul } from './unstorable-input.js';

const pg = (code: unknown) => Object.assign(new Error('pg'), { code });

describe('refusedInput', () => {
  it('keeps the errors that are our own SQL a 500', () => {
    // The 400s are proven against a real Postgres in refused-input.e2e-spec.ts.
    for (const code of ['22P02', '22012', '23505', '42601', '40P01', undefined]) {
      expect(refusedInput(pg(code)), String(code)).toBeNull();
    }
  });
});

describe('refusedForGood', () => {
  it('is false for anything that is not a refusal by Postgres itself', () => {
    // `ECONNREFUSED`, a pool timeout and a TypeError of ours must all stay a `retry`.
    for (const err of [pg('ECONNRESET'), pg('08006'), pg('XX000'), pg(23502), new TypeError('x'), null, undefined]) {
      expect(refusedForGood(err)).toBe(false);
    }
  });
});

describe('withoutNul', () => {
  it('drops the character at any depth and leaves the rest as it is', () => {
    const body = { a: 'x\0y', n: 1, no: null, list: [{ b: '\0' }, true, '\\u0000'] };
    expect(withoutNul(body)).toEqual({ a: 'xy', n: 1, no: null, list: [{ b: '' }, true, '\\u0000'] });
    expect(body.a).toBe('x\0y');
  });
});
