import path from 'node:path'

import { defineConfig } from '@playwright/test'

export default defineConfig({
  testDir: './scenarios',
  globalSetup: './ci/prepare.ts',
  testMatch: '**/*.live.spec.ts',
  projects: [{ name: 'fullstack' }],
  workers: 1,
  webServer: process.env.CI
    ? Object.entries({ auth: 3104, phoenix: 4001, community: 3107, dash: 3103 }).map(
        ([id, port]) => ({
          cwd: process.cwd(),
          command: 'exec node frontend/e2e/ci-web-server.mjs',
          env: {
            E2E_SERVER_COMMAND: `pnpm --filter @groupher/local-dev-hub exec tsx ../../frontend/e2e/ci/start-service.ts ${id}`,
          },
          url: `http://127.0.0.1:${port}/health`,
          timeout: 180_000,
          gracefulShutdown: { signal: 'SIGTERM' as const, timeout: 5000 },
        }),
      )
    : undefined,
  timeout: 120_000,
  expect: { timeout: 15_000 },
  forbidOnly: !!process.env.CI,
  outputDir: path.resolve('.playwright/scenarios/results'),
  reporter: [['list'], ['html', { open: 'never', outputFolder: '.playwright/scenarios/report' }]],
  use: { channel: 'chromium', colorScheme: 'light' },
})
