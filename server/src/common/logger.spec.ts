import { createServer, type RequestListener } from 'node:http';
import type { AddressInfo } from 'node:net';
import { Writable } from 'node:stream';
import { pino } from 'pino';
import request from 'supertest';
import { describe, expect, it, vi } from 'vitest';
import { REDACT_PATHS, requestLogger } from './logger.js';

// #443 PR3 (OWASP checklist, ADR-0009 "redact the body of /auth/*"): if anything ever logs a
// request body or a DTO, the secrets in it come out as `[redacted]`.
describe('logger redaction', () => {
  const capture = () => {
    const lines: string[] = [];
    const stream = new Writable({
      write(chunk, _enc, cb) {
        lines.push(chunk.toString());
        cb();
      },
    });
    const logger = pino({ redact: { paths: [...REDACT_PATHS], censor: '[redacted]' } }, stream);
    return { logger, lines };
  };

  it('redacts every secret body field, under req.body and in a logged DTO', () => {
    const { logger, lines } = capture();
    const secrets = {
      password: 'pw-secret-1',
      pin: '482913',
      newPassword: 'pw-secret-2',
      currentPassword: 'pw-secret-3',
      ownerPassword: 'pw-secret-4',
      tempPassword: 'pw-secret-5',
      passwordChangeToken: 'pw-secret-6',
      enrolCode: 'ABCD1234',
      apiKey: 'fake-key-1',
    };
    logger.info({ req: { body: { ...secrets, code: 'EF567890', username: 'owner' } } });
    logger.info({ dto: secrets });
    logger.info({ config: { ai: { apiKey: secrets.apiKey } } });

    const out = lines.join('\n');
    for (const v of [...Object.values(secrets), 'EF567890']) expect(out).not.toContain(v);
    expect(out).toContain('owner'); // non-secret fields survive
  });

  it('leaves an error code alone (a bare *.code would blank the SQLSTATE in 5xx logs)', () => {
    const { logger, lines } = capture();
    logger.error({ err: { code: '23505', message: 'duplicate key' } });
    expect(lines.join('')).toContain('23505');
  });
});

describe('requestLogger probe requests', () => {
  /** The request lines a server answering with `handler` writes. */
  const serve = (handler: RequestListener) => {
    const lines: { req: { url: string }; res: { statusCode: number } }[] = [];
    const stream = new Writable({
      write(chunk, _enc, cb) {
        lines.push(JSON.parse(chunk.toString()));
        cb();
      },
    });
    const log = requestLogger(pino(stream));
    return {
      lines,
      server: createServer((req, res) => {
        log(req, res);
        handler(req, res);
      }),
    };
  };
  const answer =
    (status: number): RequestListener =>
    (_req, res) => {
      res.statusCode = status;
      res.end();
    };

  it('does not log a probe that went well, but still sets the correlation id', async () => {
    const { server, lines } = serve(answer(200));
    for (const path of ['/health/live', '/health/ready', '/metrics']) {
      const res = await request(server).get(path);
      expect(res.headers['x-correlation-id']).toBeTruthy();
    }
    expect(lines).toEqual([]);
  });

  it.each([
    [503, '/health/ready'],
    [404, '/health/nope'],
    [500, '/metrics'],
    [200, '/api/v1/products'],
    [200, '/api/v1/health/live'],
    [200, '/metrics-x'],
  ])('logs %i %s', async (status, path) => {
    const { server, lines } = serve(answer(status));
    await request(server).get(path);
    expect(lines.map((l) => [l.res.statusCode, l.req.url])).toEqual([[status, path]]);
  });

  it('logs a probe whose caller gave up before the answer', async () => {
    const { server, lines } = serve(() => undefined); // hangs, as with a dead database
    await new Promise<void>((resolve) => server.listen(0, '127.0.0.1', resolve));
    const { port } = server.address() as AddressInfo;
    await expect(
      fetch(`http://127.0.0.1:${port}/health/ready`, { signal: AbortSignal.timeout(100) }),
    ).rejects.toThrow();
    await vi.waitFor(() => expect(lines.map((l) => l.req.url)).toEqual(['/health/ready']));
    server.close();
  });
});
