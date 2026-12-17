import path from 'node:path'
import { fileURLToPath } from 'node:url'

import { defineConfig } from '@playwright/test'

const baseURL = process.env.GALLERY_URL || 'https://icons-gallery.test'

export default defineConfig({
  testDir: '.',
  outputDir: path.resolve(
    path.dirname(fileURLToPath(import.meta.url)),
    '../../../../.playwright/icons-gallery',
  ),
  use: {
    baseURL,
    colorScheme: 'light',
    channel: process.env.PLAYWRIGHT_USE_SYSTEM_CHROME === '1' ? 'chrome' : 'chromium',
  },
})
