import path from 'node:path'

import { defineConfig } from '@playwright/test'

import { scenarioPorts } from '../../local/dev-hub/src/server/seed/ci'
import { repoRoot } from './fixtures/seed'

export default defineConfig({
  testDir: './scenarios',
  globalSetup: './ci/prepare.ts',
  testMatch: '**/*.live.spec.ts',
  projects: [{ name: 'fullstack' }],
  workers: 1,
  webServer:
    process.env.CI === 'true'
      ? Object.entries(scenarioPorts).map(([id, port]) => ({
          cwd: repoRoot,
          command: 'exec node frontend/e2e/ci-web-server.mjs',
          env: {
            E2E_SERVER_COMMAND: `pnpm --filter @groupher/local-dev-hub exec tsx ../../frontend/e2e/ci/start-service.ts ${id}`,
          },
          url: `http://127.0.0.1:${port}/health`,
          timeout: 180_000,
          gracefulShutdown: { signal: 'SIGTERM' as const, timeout: 5000 },
        }))
      : undefined,
  timeout: 120_000,
  expect: { timeout: 15_000 },
  forbidOnly: process.env.CI === 'true',
  outputDir: path.join(repoRoot, '.playwright/scenarios/results'),
  reporter: [
    ['list'],
    ...(process.env.SCENARIO_E2E_REPORT ? [['./reporters/scenarios.ts'] as const] : []),
    ['html', { open: 'never', outputFolder: path.join(repoRoot, '.playwright/scenarios/report') }],
  ],
  use: {
    channel: process.env.PLAYWRIGHT_USE_SYSTEM_CHROME === '1' ? 'chrome' : 'chromium',
    colorScheme: 'light',
    screenshot: 'only-on-failure',
    actionTimeout: 20_000,
  },
})
