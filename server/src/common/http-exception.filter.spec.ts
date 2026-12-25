import { describe, expect, it, vi } from 'vitest';
import {
  HttpException,
  NotFoundException,
  ServiceUnavailableException,
} from '@nestjs/common';
import { HttpExceptionFilter, toErrorEnvelope } from './http-exception.filter.js';

describe('toErrorEnvelope', () => {
  it('uses the explicit code/message/details when provided', () => {
    const ex = new HttpException(
      {
        code: 'NOT_READY',
        message: 'dependencies down',
        details: { postgres: 'down' },
      },
      503,
    );
    expect(toErrorEnvelope(ex)).toEqual({
      status: 503,
      body: {
        status: 'error',
        error: {
          code: 'NOT_READY',
          message: 'dependencies down',
          details: { postgres: 'down' },
        },
      },
    });
  });

  it('falls back to the HTTP status name as the code', () => {
    expect(toErrorEnvelope(new NotFoundException()).body.error.code).toBe(
      'NOT_FOUND',
    );
    expect(
      toErrorEnvelope(new ServiceUnavailableException()).body.error.code,
    ).toBe('SERVICE_UNAVAILABLE');
  });

  it('answers a body-parser error with its own 4xx, and only when it looks like one (#239)', () => {
    const tooLarge = Object.assign(new Error('request entity too large'), { status: 413, statusCode: 413, expose: true, type: 'entity.too.large' });
    expect(toErrorEnvelope(tooLarge)).toEqual({
      status: 413,
      body: { status: 'error', error: { code: 'PAYLOAD_TOO_LARGE', message: 'request entity too large' } },
    });
    const untyped = Object.assign(new Error('internal detail'), { status: 400, expose: true });
    expect(toErrorEnvelope(untyped).status).toBe(500);
  });

  it('hides internals for unknown errors', () => {
    const out = toErrorEnvelope(
      new Error('pg: password authentication failed'),
    );
    expect(out.status).toBe(500);
    expect(out.body.error).toEqual({
      code: 'INTERNAL_ERROR',
      message: 'Internal server error',
    });
  });

  it('routes a Postgres error through invalidUuidInput (#616; the classifier is tested in ids.spec.ts)', () => {
    const uuid = toErrorEnvelope(
      Object.assign(new Error('invalid input syntax for type uuid: "p1"'), { code: '22P02' }),
    );
    expect(uuid.status).toBe(400);
    expect(uuid.body.error.code).toBe('INVALID_ID');
  });
});

describe('HttpExceptionFilter logging', () => {
  const caught = (status: number, path: string) => {
    const logger = { error: vi.fn(), warn: vi.fn(), info: vi.fn() };
    const res = { status: vi.fn().mockReturnThis(), json: vi.fn(), setHeader: vi.fn() };
    new HttpExceptionFilter(logger as never, '/api/v1/optional').catch(
      new HttpException({ code: 'X', message: 'm' }, status),
      { switchToHttp: () => ({ getRequest: () => ({ id: 'c', path }), getResponse: () => res }) } as never,
    );
    return logger;
  };

  it('notes an expected 503/504 of the optional route without an error or a stack', () => {
    for (const status of [503, 504]) {
      const logger = caught(status, '/api/v1/optional');
      expect(logger.error).not.toHaveBeenCalled();
      expect(logger.info).toHaveBeenCalledExactlyOnceWith({ correlationId: 'c', status, code: 'X' }, expect.any(String));
    }
  });

  it('still logs a 500 there, and a 503 anywhere else, as an error', () => {
    expect(caught(500, '/api/v1/optional').error).toHaveBeenCalledOnce();
    expect(caught(503, '/api/v1/sales').error).toHaveBeenCalledOnce();
  });
});
