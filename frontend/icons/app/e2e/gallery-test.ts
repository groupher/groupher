import { stat } from 'node:fs/promises'
import path from 'node:path'

import { test as playwrightTest } from '@playwright/test'

export const test = playwrightTest.extend({
  page: async ({ page, baseURL }, use) => {
    if (!process.env.GALLERY_URL) {
      const dist = path.resolve(import.meta.dirname, '../dist')
      await stat(path.join(dist, 'index.html'))
      await page.route(`${baseURL}/**`, async (route) => {
        const pathname = new URL(route.request().url()).pathname
        const file = pathname === '/' ? 'index.html' : pathname.slice(1)
        const absolute = path.resolve(dist, file)
        if (!absolute.startsWith(dist + path.sep)) {
          await route.fulfill({ status: 400 })
          return
        }
        try {
          if ((await stat(absolute)).isFile()) {
            await route.fulfill({ path: absolute })
            return
          }
        } catch (error) {
          if ((error as NodeJS.ErrnoException).code !== 'ENOENT') throw error
        }
        await route.fulfill({ status: 404 })
      })
    }
    await use(page)
  },
})

export { expect } from '@playwright/test'
