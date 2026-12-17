import { defineConfig } from '@playwright/test'

import { ciSeedDatabase, scenarioPorts } from '../../local/dev-hub/src/server/seed/ci'
import scenarios from './playwright.scenarios.config'

ciSeedDatabase()

const phase = process.env.SCENARIO_LOAD_PHASE
if (phase !== 'prepare' && phase !== 'measure') throw new Error('Unknown Load phase')
const ports =
  phase === 'measure'
    ? [scenarioPorts.phoenix]
    : [scenarioPorts.phoenix, scenarioPorts.auth, scenarioPorts.community]
const listenerUrls = new Set(ports.map((port) => `http://127.0.0.1:${port}/health`))

export default defineConfig({
  ...scenarios,
  globalSetup: undefined,
  webServer: Array.isArray(scenarios.webServer)
    ? scenarios.webServer.filter(({ url }) => url && listenerUrls.has(url))
    : undefined,
  testDir: './load',
  testMatch: '**/*.load.spec.ts',
  timeout: 240_000,
  reporter: [['list']],
})
