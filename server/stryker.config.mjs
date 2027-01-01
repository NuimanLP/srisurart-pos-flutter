// Mutation test of the money code: Stryker changes one thing at a time and runs the tests of
// that area. A mutant that survives is a bug no test would see. A report, not a gate, and
// slow (minutes to an hour per area), so weekly and never on a PR:
//
//   MUTATION_AREA=returns pnpm test:mutation    # with the e2e datastores up
//
// Read reports/mutation/<area>.html. Races are not in the lists: they are slow and see a
// missing lock, which Stryker does not remove from a SQL string.
//
// A changed constant at the top of a file (an error code, `MECHANIC_CREDIT`) is listed as survived
// although tests do fail on it: Stryker does not switch that change on. Try such a one by hand.
const AREAS = {
  arithmetic: {
    mutate: ['src/common/money.ts', 'src/purchasing/weighted-average.ts'],
    tests: ['src/common/money.spec.ts', 'src/purchasing/weighted-average.spec.ts'],
  },
  sales: {
    mutate: ['src/sales/sales.service.ts'],
    tests: [
      'test/sales.e2e-spec.ts',
      'test/sales-ledger.e2e-spec.ts',
      'test/sale-reads.e2e-spec.ts',
      'test/payment-accounts.e2e-spec.ts',
      'test/sync-push.e2e-spec.ts',
      'test/books.e2e-spec.ts',
      'test/cache-invalidation.e2e-spec.ts',
    ],
  },
  voids: {
    mutate: ['src/sales/void.service.ts'],
    tests: [
      'test/sale-reads.e2e-spec.ts',
      'test/sales.e2e-spec.ts',
      'test/idempotency-money.e2e-spec.ts',
      'test/books.e2e-spec.ts',
      'test/cache-invalidation.e2e-spec.ts',
    ],
  },
  returns: { mutate: ['src/returns/returns.service.ts'], tests: ['test/returns.e2e-spec.ts'] },
  credit: {
    mutate: ['src/mechanics/credit-payments.service.ts'],
    tests: ['test/credit-payments.e2e-spec.ts'],
  },
  shifts: { mutate: ['src/shifts/shifts.service.ts'], tests: ['test/shifts.e2e-spec.ts'] },
  purchasing: {
    mutate: ['src/purchasing/purchase-orders.service.ts'],
    tests: ['test/purchase-orders.e2e-spec.ts'],
  },
  idempotency: {
    mutate: ['src/idempotency/idempotency.service.ts'],
    tests: ['test/idempotency.e2e-spec.ts', 'test/idempotency-money.e2e-spec.ts'],
  },
};

const name = process.env.MUTATION_AREA;
const area = AREAS[name];
if (!area) throw new Error(`MUTATION_AREA must be one of: ${Object.keys(AREAS).join(', ')}`);

export default {
  packageManager: 'pnpm',
  testRunner: 'vitest',
  // Named, because pnpm's node_modules hides it from Stryker's own search.
  plugins: ['@stryker-mutator/vitest-runner'],
  vitest: { configFile: name === 'arithmetic' ? 'vitest.config.ts' : 'vitest.config.e2e.ts' },
  testFiles: area.tests,
  mutate: area.mutate,
  coverageAnalysis: 'perTest',
  // The e2e suites share one Postgres and refuse a second run beside them.
  concurrency: 1,
  timeoutMS: 30_000,
  reporters: ['clear-text', 'html', 'json'],
  clearTextReporter: { allowColor: false, reportTests: false },
  htmlReporter: { fileName: `reports/mutation/${name}.html` },
  jsonReporter: { fileName: `reports/mutation/${name}.json` },
  tempDirName: '.stryker-tmp',
  thresholds: { high: 100, low: 80, break: null },
};
