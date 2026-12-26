import { createHash } from 'node:crypto';

export interface AppConfig {
  port: number;
  instanceId: string;
  logLevel: string;
  databaseUrl: string;
  adminDatabaseUrl: string;
  /** Per-process pool size. instances × poolSize must stay ≤ 80% of max_connections. */
  dbPoolSize: number;
  redisCacheUrl: string;
  redisQueueUrl: string;
  /**
   * ioredis `commandTimeout` for the app's own Redis clients (#140). A timed-out command
   * fails open exactly like a dropped connection. Not applied to BullMQ's connections.
   */
  redisCommandTimeoutMs: number;
  jwtPlatformSecret: string;
  /** Required only for API instances handling /auth/* (ADR-0009). */
  jwtPrivateKey?: string;
  /** Required only for API instances handling /auth/* and API validation. */
  jwtPublicKeys?: string[];
  /** Optional active signing key ID (defaults to 'key-1'). */
  jwtKeyId?: string;
  /** Allowed CORS origins (defaults to '*' or localhost in dev). */
  corsOrigins?: string[];
  /** Optional etcd URL for dynamic runtime config (ADR-0013, 07_CICD_DEPLOY §8). */
  etcdUrl?: string;
  /** Optional etcd root password. */
  etcdPassword?: string;
  /** Optional allowlist of admin IPs allowed to access /api/v1/platform (slice 24 / #270). */
  platformAdminIps?: string[];
  /** Whether the server falls back to issuing RC/CN when omitted by client (C16, default: true). */
  docNumberFallback?: boolean;
  /**
   * The commit the running image was built from (`GIT_SHA`, a build-arg the release job bakes
   * into the image — server.yml `build-image`). `null` when unset or not a hex SHA (a local
   * build), never a guess. Shown by `GET /platform/system`.
   */
  gitSha?: string | null;
  /** Vision model that drafts product fields from a photo. Absent = the feature is off. */
  ai?: AiConfig;
  /** Why a non-blank AI setting was ignored; logged once at boot, never a boot failure. */
  aiConfigError?: string;
}

export interface AiConfig {
  /** Origin of an Ollama server, no trailing slash; Google's when `apiKey` is set. */
  baseUrl: string;
  model: string;
  /** Google Gemini's key: photos go to Google and not to Ollama. A secret — never log this object. */
  apiKey?: string;
  timeoutMs: number;
}

export const APP_CONFIG = Symbol('APP_CONFIG');

function required(env: NodeJS.ProcessEnv, name: string): string {
  const v = env[name];
  if (!v) throw new Error(`Missing required environment variable ${name}`);
  return v;
}

const DEV_ONLY_PREFIX = 'dev-only-';

/**
 * sha256 of the dummy RS256 pair `server/.env.example` ships (JWT_PRIVATE_KEY / JWT_PUBLIC_KEYS),
 * taken over the PEM with whitespace and literal `\n` / `\r` escapes removed — a hash, so the key
 * material is not copied into src. That private key is public in this repo's history: trusting
 * either half lets anyone forge a tenant token.
 */
const PUBLIC_DUMMY_KEY_SHA256 = new Set([
  'd65b21f4fac0719ba91f5060027add194b90785095c15eb96a13fbf70b890ef6', // JWT_PRIVATE_KEY
  '9de63fe69c04d6eef2bec3fd421384a73c62b9523da916051cf6e15bd8b33e07', // JWT_PUBLIC_KEYS
]);

function isPublicDummyKey(pem: string): boolean {
  const normalized = pem.replace(/\\[rn]/g, '').replace(/\s/g, '');
  return PUBLIC_DUMMY_KEY_SHA256.has(createHash('sha256').update(normalized).digest('hex'));
}

/**
 * #410 (follow-up to #398): `server/.env.example` ships public placeholder secrets
 * (`dev-only-*` values and a dummy RS256 pair) so `cp .env.example .env` boots local dev / CI
 * without setup. They are public in this repo's history, so a process holding one refuses to
 * boot unless `ALLOW_DEV_SECRETS` is exactly `true` — set only by `.env.example` and the e2e
 * vitest config, never on a real host. Deliberately NOT keyed off `NODE_ENV`: the Dockerfile
 * sets `NODE_ENV=production` unconditionally, so the dev compose stack is "production" too.
 *
 * Checked: POSTGRES_PASSWORD (only when it builds `adminDatabaseUrl`), JWT_PLATFORM_SECRET,
 * ETCD_ROOT_PASSWORD / legacy ETCD_PASSWORD, JWT_PRIVATE_KEY / JWT_PUBLIC_KEYS (api instances),
 * BULL_BOARD_PASSWORD (`bull-board.ts`), and the password inside DATABASE_URL /
 * DATABASE_ADMIN_URL / REDIS_CACHE_URL / REDIS_QUEUE_URL (`refusePublicSecretInUrl`) — the only
 * way POS_APP_PASSWORD / REDIS_PASSWORD reach this process. Not checked: GRAFANA_* / K6_* never
 * reach `server/src`. The error names the variable, never the value.
 */
export function refusePublicSecret(
  env: NodeJS.ProcessEnv,
  name: string,
  value: string | undefined,
): void {
  if (value === undefined || env.ALLOW_DEV_SECRETS === 'true') return;
  if (value.startsWith(DEV_ONLY_PREFIX) || isPublicDummyKey(value)) {
    throw new Error(
      `${name} is still the public placeholder from server/.env.example — refusing to boot. ` +
        `Set a real value for ${name} (ALLOW_DEV_SECRETS=true is for a local dev/CI stack only).`,
    );
  }
}

/**
 * `refusePublicSecret` for the password a connection URL carries — the userinfo password
 * (`postgres://u:pw@…`, `redis://:pw@…`) and the `?password=` query parameter, which both pg and
 * ioredis also honour. A string WHATWG `URL` cannot parse may still be one the driver accepts
 * (scheme-less `host:6379?password=…`, a unix-socket `postgres://u:pw@/db`), so it is split on
 * URL delimiters and every piece is checked instead — the check never depends on the parse.
 */
export function refusePublicSecretInUrl(
  env: NodeJS.ProcessEnv,
  name: string,
  url: string | undefined,
): void {
  if (url === undefined || env.ALLOW_DEV_SECRETS === 'true') return;
  let candidates: string[];
  try {
    const u = new URL(url);
    candidates = [safeDecode(u.password), u.searchParams.get('password') ?? ''];
  } catch {
    candidates = safeDecode(url).split(/[:@/?&=#]/);
  }
  for (const c of candidates) refusePublicSecret(env, `the password in ${name}`, c);
}

function safeDecode(s: string): string {
  try {
    return decodeURIComponent(s);
  } catch {
    return s; // malformed %-escape: check the raw form
  }
}

/**
 * A positive integer, or `fallback` when unset. Refuses `0` and garbage outright: ioredis
 * takes any number as a timeout, so `0` or `NaN` would time every command out at once.
 */
function positiveInt(env: NodeJS.ProcessEnv, name: string, fallback: number): number {
  const raw = env[name];
  if (raw === undefined || raw === '') return fallback;
  const n = Number(raw);
  if (!Number.isInteger(n) || n <= 0) {
    throw new Error(`${name} must be a positive integer (milliseconds), got '${raw}'`);
  }
  return n;
}

/**
 * A comma-separated allowlist, or `undefined` when the variable is absent or blank.
 *
 * Compose always *sets* these (`${KEY:-}` in docker-compose.yml's `x-app-env`, #367), so blank
 * has to mean "unset" — that is what keeps the historical default (CORS `'*'`, platform
 * allowlist = loopback only). But a value with content that yields no entry — `","`, `";"`,
 * `",,"` — is a typo, and silently degrading it to `undefined` would reopen CORS to `'*'` with
 * nothing in the log to say so. Validate first, then fall back (CLAUDE.md, learned at #22/#24).
 */
function csvAllowlist(env: NodeJS.ProcessEnv, name: string): string[] | undefined {
  const raw = env[name];
  if (raw === undefined || raw.trim() === '') return undefined;
  const items = raw
    .split(',')
    .map((v) => v.trim())
    .filter(Boolean);
  if (items.length === 0) {
    throw new Error(`${name} is set but lists no entry (got '${raw}') — leave it empty to disable`);
  }
  return items;
}

function parsePublicKeys(raw: string): string[] {
  const trimmed = raw.trim();
  if (trimmed.startsWith('{')) {
    try {
      const parsed = JSON.parse(trimmed) as Record<string, string>;
      return Object.values(parsed);
    } catch {
      // fallback to split
    }
  }
  return trimmed.split(',').map((k) => k.trim());
}

export function loadConfig(env = process.env): AppConfig {
  const instanceId = env.INSTANCE_ID ?? 'local';
  const isApi = instanceId.startsWith('api') || instanceId === 'local';
  const dbUrl = required(env, 'DATABASE_URL');
  refusePublicSecretInUrl(env, 'DATABASE_URL', dbUrl);
  let adminDbUrl = env.DATABASE_ADMIN_URL;
  refusePublicSecretInUrl(env, 'DATABASE_ADMIN_URL', adminDbUrl);
  if (adminDbUrl === undefined) {
    const postgresPassword = env.POSTGRES_PASSWORD ?? 'dev-only-postgres';
    refusePublicSecret(env, 'POSTGRES_PASSWORD', postgresPassword);
    adminDbUrl = dbUrl.replace(
      /\/\/[^@]*@/,
      `//${env.POSTGRES_USER ?? 'postgres'}:${postgresPassword}@`,
    );
  }

  const redisCacheUrl = required(env, 'REDIS_CACHE_URL');
  refusePublicSecretInUrl(env, 'REDIS_CACHE_URL', redisCacheUrl);
  const redisQueueUrl = required(env, 'REDIS_QUEUE_URL');
  refusePublicSecretInUrl(env, 'REDIS_QUEUE_URL', redisQueueUrl);

  const jwtPlatformSecret = required(env, 'JWT_PLATFORM_SECRET');
  refusePublicSecret(env, 'JWT_PLATFORM_SECRET', jwtPlatformSecret);

  // Name whichever variable actually supplied the value — ETCD_PASSWORD is the legacy name
  // (etcdPassword falls back to it), so a placeholder reaching config only through ETCD_PASSWORD
  // must not be reported as ETCD_ROOT_PASSWORD, a variable that was never even read.
  if (env.ETCD_ROOT_PASSWORD !== undefined) {
    refusePublicSecret(env, 'ETCD_ROOT_PASSWORD', env.ETCD_ROOT_PASSWORD);
  } else if (env.ETCD_PASSWORD !== undefined) {
    refusePublicSecret(env, 'ETCD_PASSWORD', env.ETCD_PASSWORD);
  }
  const etcdPassword = env.ETCD_ROOT_PASSWORD ?? env.ETCD_PASSWORD;

  const jwtPrivateKey = isApi ? required(env, 'JWT_PRIVATE_KEY') : undefined;
  refusePublicSecret(env, 'JWT_PRIVATE_KEY', jwtPrivateKey);
  const jwtPublicKeys = isApi ? parsePublicKeys(required(env, 'JWT_PUBLIC_KEYS')) : undefined;
  for (const key of jwtPublicKeys ?? []) refusePublicSecret(env, 'JWT_PUBLIC_KEYS', key);

  return {
    port: Number(env.PORT ?? 3000),
    instanceId,
    logLevel: env.LOG_LEVEL ?? 'info',
    databaseUrl: dbUrl,
    adminDatabaseUrl: adminDbUrl,
    dbPoolSize: Number(env.DB_POOL_SIZE ?? 5),
    redisCacheUrl,
    redisQueueUrl,
    redisCommandTimeoutMs: positiveInt(env, 'REDIS_COMMAND_TIMEOUT_MS', 1000),
    jwtPlatformSecret,
    jwtPrivateKey,
    jwtPublicKeys,
    jwtKeyId: env.JWT_KEY_ID ?? 'key-1',
    corsOrigins: csvAllowlist(env, 'CORS_ORIGINS'),
    etcdUrl: env.ETCD_URL,
    etcdPassword,
    platformAdminIps: csvAllowlist(env, 'PLATFORM_ADMIN_IPS'),
    docNumberFallback: env.DOC_NUMBER_FALLBACK !== 'false',
    gitSha: parseGitSha(env.GIT_SHA),
    ...parseAiConfig(env),
  };
}

/** Below nginx's `proxy_read_timeout` (30 s), so the client gets our 504 and not nginx's. */
const AI_TIMEOUT_MAX_MS = 25_000;
/** The most allowed: a photo that has to wait for a cold model took 18 s (gemma4:12b). */
const AI_TIMEOUT_DEFAULT_MS = AI_TIMEOUT_MAX_MS;

/** In code, not settings: another host would be handed the key, and the request fits this model. */
const GEMINI_ORIGIN = 'https://generativelanguage.googleapis.com';
const GEMINI_MODEL = 'gemini-3.5-flash-lite';

/**
 * `AI_GEMINI_API_KEY` = Google Gemini; else `AI_OLLAMA_URL` + `AI_OLLAMA_MODEL` = Ollama; neither
 * = off. `AI_TIMEOUT_MS` is for both. No fallback from one to the other. Unlike the settings
 * above, a bad value turns the feature off instead of refusing to boot: this is an optional
 * typing aid, and a typo in it must not stop the shop from selling.
 */
export function parseAiConfig(
  env: NodeJS.ProcessEnv,
): Pick<AppConfig, 'ai' | 'aiConfigError'> {
  const apiKey = env.AI_GEMINI_API_KEY?.trim();
  const rawUrl = env.AI_OLLAMA_URL?.trim();
  if (!apiKey && !rawUrl) return {};
  const rawTimeout = env.AI_TIMEOUT_MS?.trim();
  const timeoutMs = rawTimeout ? Number(rawTimeout) : AI_TIMEOUT_DEFAULT_MS;
  if (!Number.isInteger(timeoutMs) || timeoutMs < 1000 || timeoutMs > AI_TIMEOUT_MAX_MS) {
    return { aiConfigError: `AI_TIMEOUT_MS must be an integer from 1000 to ${AI_TIMEOUT_MAX_MS}` };
  }
  if (apiKey) {
    if (!/^[\x21-\x7e]+$/.test(apiKey)) {
      return { aiConfigError: 'AI_GEMINI_API_KEY has a space or a character no key has' };
    }
    return { ai: { baseUrl: GEMINI_ORIGIN, model: GEMINI_MODEL, apiKey, timeoutMs } };
  }
  if (!rawUrl) return {};
  let url: URL;
  try {
    url = new URL(rawUrl);
  } catch {
    return { aiConfigError: 'AI_OLLAMA_URL is not a URL' };
  }
  if (url.protocol !== 'http:' && url.protocol !== 'https:') {
    return { aiConfigError: 'AI_OLLAMA_URL must be http:// or https://' };
  }
  if (url.username || url.password) {
    return { aiConfigError: 'AI_OLLAMA_URL must not carry a user name or password' };
  }
  if (url.pathname !== '/' || url.search || url.hash) {
    return { aiConfigError: 'AI_OLLAMA_URL must be host and port only, without a path' };
  }
  const model = env.AI_OLLAMA_MODEL?.trim();
  if (!model) return { aiConfigError: 'AI_OLLAMA_MODEL is required when AI_OLLAMA_URL is set' };
  return { ai: { baseUrl: url.origin, model, timeoutMs } };
}

/** A 7–40 character lower-case hex commit id, or null — validated, never passed through raw. */
export function parseGitSha(raw: string | undefined): string | null {
  const v = raw?.trim().toLowerCase();
  return v && /^[0-9a-f]{7,40}$/.test(v) ? v : null;
}
