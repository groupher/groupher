import { randomUUID } from 'node:crypto'

import { test as base, type BrowserContext, type Page } from '@playwright/test'

import {
  assertPreparedRole,
  type ThemeSeedRole,
} from '../../../local/dev-hub/src/server/seed/cases/roles'
import { ciSeedDatabase } from '../../../local/dev-hub/src/server/seed/ci'
import {
  GROUPHER_AUTH_SIGNED_IN_COOKIE,
  GROUPHER_AUTH_TOKEN_COOKIE,
} from '../../../packages/contracts/src/auth'
import { flushNotifications } from './notification-diagnostics'
import { observe } from './observation'
import { hub, seed, themeCase } from './seed'

type Sites = { community: string; workspace: string }
type Role = 'owner' | 'editor' | 'limited' | 'member'
type MemberIdentity = { alias: string; login: string; id?: string }
type Users = {
  memberIdentity: () => MemberIdentity
  community: string
  open: (role: Role, sharedAuth?: boolean) => Promise<Page>
  signIn: (page: Page, role: Role, sharedAuth?: boolean) => Promise<void>
  grantGlobal: (role: Role, permission: string) => Promise<void>
}

export const test = base.extend<{ users: Users; seedRoles: ThemeSeedRole[] }, { sites: Sites }>({
  seedRoles: [[], { option: true }],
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

  users: async ({ browser, sites, seedRoles }, use, testInfo) => {
    const run = `e2e-${randomUUID().slice(0, 12)}`
    testInfo.annotations.push({ type: 'seed run', description: run })
    const contexts: BrowserContext[] = []
    let member: MemberIdentity | undefined
    try {
      const sessions = await observe('fixture.seed', () => themeCase(run, seedRoles))
      const signIn = async (page: Page, role: Role, sharedAuth = false) => {
        assertPreparedRole(role, seedRoles)
        const context = page.context()
        if (!contexts.includes(context)) throw new Error('Cannot sign in outside the Seed run')
        if (sharedAuth) ciSeedDatabase()
        const prepared = sessions.get(role)
        sessions.delete(role)
        const { accessToken } = await observe('fixture.login', () =>
          prepared && Date.parse(prepared.accessExpiresAt) > Date.now()
            ? Promise.resolve(prepared)
            : seed<{ accessToken: string }>(run, 'user', 'login', '--as', role),
        )
        if (sharedAuth) {
          const scope = { domain: '.groupher.localhost', path: '/' }
          await context.addCookies([
            { ...scope, name: GROUPHER_AUTH_TOKEN_COOKIE, value: accessToken, httpOnly: true },
            { ...scope, name: GROUPHER_AUTH_SIGNED_IN_COOKIE, value: '1' },
          ])
        } else {
          for (const url of Object.values(sites)) {
            await context.addCookies([
              { name: GROUPHER_AUTH_TOKEN_COOKIE, value: accessToken, url, httpOnly: true },
              { name: GROUPHER_AUTH_SIGNED_IN_COOKIE, value: '1', url },
            ])
          }
        }
      }
      await use({
        community: run,
        memberIdentity: () => {
          if (!member) throw new Error('Open the member account before reading its Seed identity')
          return member
        },
        signIn,
        grantGlobal: async (role, permission) => {
          assertPreparedRole(role, seedRoles)
          sessions.delete(role)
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
          assertPreparedRole(role, seedRoles)
          if (role === 'member') {
            const created = await observe('fixture.member', () =>
              seed<MemberIdentity[]>(run, 'user', 'create', '--alias', role),
            )
            if (created.length !== 1 || created[0].alias !== role)
              throw new Error('Expected exactly one member in this Seed run')
            member = created[0]
          }
          const context = await browser.newContext({ colorScheme: 'light' })
          contexts.push(context)
          const page = await context.newPage()
          await signIn(page, role, sharedAuth)
          return page
        },
      })
    } finally {
      await flushNotifications()
      await observe('fixture.context-close', () =>
        Promise.all(contexts.map((context) => context.close())),
      )
      if (testInfo.status === 'passed') {
        await observe('fixture.cleanup-preview', () => seed(run, 'cleanup', 'run'))
        await observe('fixture.cleanup-apply', () => seed(run, 'cleanup', 'run', '--apply'))
      }
    }
  },
})
export { expect } from '@playwright/test'
