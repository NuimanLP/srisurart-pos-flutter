import { defineConfig } from '@playwright/test';

export default defineConfig({
  testDir: '.',
  workers: 1,
  timeout: 30_000,
  globalTimeout: 300_000,
  forbidOnly: !!process.env.CI,
  // WebKit is the engine of the shop's iPad, and the one the update notice failed in.
  projects: [
    { name: 'chromium', use: { browserName: 'chromium' } },
    { name: 'webkit', use: { browserName: 'webkit' } },
  ],
});
