import { randomUUID } from 'node:crypto'

import { test as base, type BrowserContext, type Page } from '@playwright/test'

import {
  GROUPHER_AUTH_SIGNED_IN_COOKIE,
  GROUPHER_AUTH_TOKEN_COOKIE,
} from '../../../packages/contracts/src/auth'
import { hub, seed } from './seed'

type Sites = { community: string; dash: string }
type Role = 'owner' | 'editor' | 'limited' | 'member'
type Users = { community: string; open: (role: Role) => Promise<Page> }

export const test = base.extend<{ users: Users }, { sites: Sites }>({
  sites: [
    async ({}, use) => {
      const origins = {} as Sites
      for (const app of ['community', 'dash'] as const) {
        if (process.env.CI) {
          origins[app] = new URL(process.env[`E2E_${app.toUpperCase()}_URL`]!).origin
        } else {
          await hub('start', app)
          origins[app] = new URL(await hub('url', app)).origin
        }
      }
      await use(origins)
    },
    { scope: 'worker', timeout: 240_000 },
  ],

  users: async ({ browser, sites }, use) => {
    const run = `e2e-${randomUUID().slice(0, 12)}`
    const contexts: BrowserContext[] = []
    try {
      await seed(run, 'case', 'theme-edit-permission', '--community', run)
      await use({
        community: run,
        open: async (role) => {
          if (role === 'member') await seed(run, 'user', 'create', '--alias', role)
          const accessToken = (
            await seed<{ accessToken: string }>(run, 'user', 'login', '--as', role)
          ).accessToken
          const context = await browser.newContext({ colorScheme: 'light' })
          contexts.push(context)
          for (const url of Object.values(sites)) {
            await context.addCookies([
              { name: GROUPHER_AUTH_TOKEN_COOKIE, value: accessToken, url, httpOnly: true },
              { name: GROUPHER_AUTH_SIGNED_IN_COOKIE, value: '1', url },
            ])
          }
          return context.newPage()
        },
      })
    } finally {
      await Promise.all(contexts.map((context) => context.close()))
      await seed(run, 'cleanup', 'run')
      await seed(run, 'cleanup', 'run', '--apply')
    }
  },
})
export { expect } from '@playwright/test'
