import path from 'node:path'

import { defineConfig } from '@playwright/test'

import { scenarioPorts } from '../../local/dev-hub/src/server/seed/ci'
import { shardFiles } from './ci/browser-shards.mjs'
import { runtimeForShard } from './ci/runtime-plan.mjs'
import { repoRoot } from './fixtures/seed'

const workers = process.env.SCENARIO_E2E_WORKERS ?? '1'
if (!['1', '2'].includes(workers)) throw new Error('SCENARIO_E2E_WORKERS 仅支持 1 或 2')

const shard = process.env.SCENARIO_E2E_SHARD
const selection = shardFiles(shard)
const runtime = runtimeForShard(shard)
const monitor = '**/workspace/monitor.live.spec.ts'

export default defineConfig({
  testDir: './scenarios',
  globalSetup: './ci/prepare.ts',
  globalTeardown: './ci/teardown.ts',
  ...selection,
  // 仅 CI 双 worker 提前调度 Monitor；本地和单 worker 保留完整 fullstack 入口。
  projects:
    process.env.CI === 'true' && workers === '2' && (!shard || shard === '1')
      ? [
          { name: 'monitor', testMatch: monitor },
          { name: 'fullstack', testIgnore: monitor },
        ]
      : [{ name: 'fullstack' }],
  workers: Number(workers),
  fullyParallel: false,
  webServer:
    process.env.CI === 'true'
      ? Object.entries(scenarioPorts)
          .filter(([id]) => runtime.services.includes(id))
          .map(([id, port]) => ({
            cwd: repoRoot,
            command: 'exec bun frontend/e2e/ci-web-server.mjs',
            env: {
              E2E_SERVER_COMMAND: `pnpm --filter @groupher/local-dev-hub exec bun ../../frontend/e2e/ci/start-service.ts ${id}`,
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
