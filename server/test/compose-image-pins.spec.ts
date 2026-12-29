import { readFileSync } from 'node:fs';
import { join } from 'node:path';

// #401 — every external `image:` in these compose files must be pinned to a digest
// (`name:tag@sha256:<digest>`), same policy as the base images in Dockerfile. Our own
// images (built locally, or GHCR images pinned by CI in deploy/compose/vm.override.yml)
// are exempt — they are not what this ticket is about, and vm.override.yml pins by
// ${IMAGE_TAG}, not a literal digest in the file.
const OWN_IMAGE_PREFIXES = ['srisurart-pos/', 'ghcr.io/nuimanlp/'];

function extractImageLines(path: string): string[] {
  const text = readFileSync(path, 'utf8');
  return text
    .split('\n')
    .map((line) => line.trim())
    .filter((line) => line.startsWith('image:'));
}

// Bull Board only shows jobs. It must not hold the keys of the platform, the database or the logins, so its
// environment is written out in docker-compose.yml and never `<<: *app-env`.
it('bull-board gets exactly the variables src/bull-board.ts reads', () => {
  const compose = readFileSync(join(__dirname, '..', 'docker-compose.yml'), 'utf8').replace(/\r/g, '');
  const service = /^  bull-board:\n([\s\S]*?)^  \w/m.exec(compose)![1];
  const environment = /^    environment:\n([\s\S]*?)^    \w/m.exec(service)![1];
  const names = [...environment.matchAll(/^      ([^\s#:]+):/gm)].map((m) => m[1]);
  expect(names.sort()).toEqual(
    ['ALLOW_DEV_SECRETS', 'BULL_BOARD_PASSWORD', 'BULL_BOARD_USER', 'LOG_LEVEL', 'PORT', 'REDIS_QUEUE_URL'],
  );
});

describe('compose files pin every external image to a digest (#401)', () => {
  it.each([
    ['server/docker-compose.yml', join(__dirname, '..', 'docker-compose.yml')],
    ['deploy/compose/monitoring.yml', join(__dirname, '..', '..', 'deploy', 'compose', 'monitoring.yml')],
    ['deploy/compose/observability.yml', join(__dirname, '..', '..', 'deploy', 'compose', 'observability.yml')],
  ])('%s', (_label, path) => {
    const imageLines = extractImageLines(path);
    expect(imageLines.length).toBeGreaterThan(0);

    for (const line of imageLines) {
      const image = line.replace(/^image:\s*/, '');
      const isOwnImage = OWN_IMAGE_PREFIXES.some((prefix) => image.startsWith(prefix));
      if (isOwnImage) continue;

      expect(image, `${image} must be pinned as name:tag@sha256:<digest>`).toMatch(/@sha256:[0-9a-f]{64}$/);
    }
  });
});
