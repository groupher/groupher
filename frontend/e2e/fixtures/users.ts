import { randomUUID } from 'node:crypto'

import { test as base, type BrowserContext, type Page } from '@playwright/test'

import { ciSeedDatabase } from '../../../local/dev-hub/src/server/seed/ci'
import {
  GROUPHER_AUTH_SIGNED_IN_COOKIE,
  GROUPHER_AUTH_TOKEN_COOKIE,
} from '../../../packages/contracts/src/auth'
import { hub, seed } from './seed'

type Sites = { community: string; workspace: string }
type Role = 'owner' | 'editor' | 'limited' | 'member'
type Users = {
  community: string
  open: (role: Role, sharedAuth?: boolean) => Promise<Page>
  signIn: (page: Page, role: Role, sharedAuth?: boolean) => Promise<void>
  grantGlobal: (role: Role, permission: string) => Promise<void>
}

export const test = base.extend<{ users: Users }, { sites: Sites }>({
  sites: [
    async ({}, use) => {
      const origins = {} as Sites
      for (const app of ['community', 'workspace'] as const) {
        if (process.env.CI === 'true') {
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

  users: async ({ browser, sites }, use, testInfo) => {
    const run = `e2e-${randomUUID().slice(0, 12)}`
    testInfo.annotations.push({ type: 'seed run', description: run })
    const contexts: BrowserContext[] = []
    try {
      await seed(run, 'case', 'theme-edit-permission', '--community', run)
      const signIn = async (page: Page, role: Role, sharedAuth = false) => {
        const context = page.context()
        if (!contexts.includes(context)) throw new Error('Cannot sign in outside the Seed run')
        if (sharedAuth) ciSeedDatabase()
        const accessToken = (
          await seed<{ accessToken: string }>(run, 'user', 'login', '--as', role)
        ).accessToken
        if (sharedAuth) {
          const scope = { domain: '.groupher.localhost', path: '/' }
          await context.addCookies([
            { ...scope, name: GROUPHER_AUTH_TOKEN_COOKIE, value: accessToken, httpOnly: true },
            { ...scope, name: GROUPHER_AUTH_SIGNED_IN_COOKIE, value: '1' },
          ])
          return
        }
        for (const url of Object.values(sites)) {
          await context.addCookies([
            { name: GROUPHER_AUTH_TOKEN_COOKIE, value: accessToken, url, httpOnly: true },
            { name: GROUPHER_AUTH_SIGNED_IN_COOKIE, value: '1', url },
          ])
        }
      }
      await use({
        community: run,
        signIn,
        grantGlobal: async (role, permission) => {
          await seed(
            run,
            'user',
            'grant',
            '--as',
            role,
            '--scope',
            'global',
            '--permissions',
            permission,
          )
        },
        open: async (role, sharedAuth) => {
          if (role === 'member') await seed(run, 'user', 'create', '--alias', role)
          const context = await browser.newContext({ colorScheme: 'light' })
          contexts.push(context)
          const page = await context.newPage()
          await signIn(page, role, sharedAuth)
          return page
        },
      })
    } finally {
      await Promise.all(contexts.map((context) => context.close()))
      if (testInfo.status === 'passed') {
        await seed(run, 'cleanup', 'run')
        await seed(run, 'cleanup', 'run', '--apply')
      }
    }
  },
})
export { expect } from '@playwright/test'
