import { defineConfig, devices } from '@playwright/test';

// An iPad on its side, the shop's till.
const viewport = { width: 1180, height: 820 };

export default defineConfig({
  testDir: 'tests',
  outputDir: 'test-results',
  // One at a time: a test stops the API, another swaps the web files. No retry: a test that passes on
  // the second try has found something.
  workers: 1,
  retries: 0, repeatEach: 20,
  timeout: 120_000,
  globalTimeout: 8 * 60_000,
  expect: { timeout: 30_000 },
  reporter: [['list']],
  use: {
    baseURL: 'https://127.0.0.1:18443',
    ignoreHTTPSErrors: true,
    locale: 'th-TH',
    timezoneId: 'Asia/Bangkok',
    viewport,
    actionTimeout: 15_000,
    trace: 'retain-on-failure',
    screenshot: 'only-on-failure',
  },
  projects: [
    {
      name: 'chromium',
      use: { ...devices['Desktop Chrome'], viewport, launchOptions: { args: ['--ignore-certificate-errors'] } },
    },
    // What depends on the engine: storage, focus and keys, the service worker, going offline.
    { name: 'webkit', use: { ...devices['Desktop Safari'], viewport }, grep: /@webkit/ },
  ],
});
