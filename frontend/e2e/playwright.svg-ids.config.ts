import { defineConfig } from '@playwright/test'

export default defineConfig({
  testDir: './tests/svg-ids',
  outputDir: '../../.playwright/svg-ids',
  use: { channel: process.env.PLAYWRIGHT_USE_SYSTEM_CHROME === '1' ? 'chrome' : 'chromium' },
})
