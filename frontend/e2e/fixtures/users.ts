import { randomUUID } from 'node:crypto'

import { test as base, type BrowserContext, type Page } from '@playwright/test'

import type { ThemeSession } from '../../../local/dev-hub/src/server/seed/cases/prepare'
import {
  assertPreparedRole,
  type ThemeSeedRole,
} from '../../../local/dev-hub/src/server/seed/cases/roles'
import { ciSeedDatabase } from '../../../local/dev-hub/src/server/seed/ci'
import { measureSeed } from '../../../local/dev-hub/src/server/seed/observation'
import {
  GROUPHER_AUTH_SIGNED_IN_COOKIE,
  GROUPHER_AUTH_TOKEN_COOKIE,
} from '../../../packages/contracts/src/auth'
import { flushNotifications } from './notification-diagnostics'
import { observe, observeRequestOrigins } from './observation'
import { hub, seed, themeCase } from './seed'

type SiteApp = 'community' | 'workspace'
type Sites = { community: string; workspace: string }
type Role = 'owner' | 'editor' | 'limited' | 'member'
type MemberIdentity = { alias: string; login: string; id?: string }
type PreparedUsers = {
  run: string
  sessions: Map<string, ThemeSession>
  failed: boolean
}
type Users = {
  memberIdentity: () => MemberIdentity
  community: string
  open: (role: Role, sharedAuth?: boolean) => Promise<Page>
  signIn: (page: Page, role: Role, sharedAuth?: boolean) => Promise<void>
  grantGlobal: (role: Role, permission: string) => Promise<void>
}

export const test = base.extend<
  { users: Users; seedRoles: ThemeSeedRole[] },
  {
    sites: Sites
    siteApps: SiteApp[]
    sharedSeedRoles: ThemeSeedRole[] | undefined
    sharedUsers: PreparedUsers | undefined
  }
>({
  context: async ({ context }, use) => {
    const flush = observeRequestOrigins(context)
    try {
      await use(context)
    } finally {
      await flush()
    }
  },
  seedRoles: [[], { option: true }],
  sharedSeedRoles: [undefined, { option: true, scope: 'worker' }],
  sharedUsers: [
    async ({ sharedSeedRoles }, use) => {
      if (!sharedSeedRoles) return use(undefined)
      const run = `e2e-${randomUUID().slice(0, 12)}`
      const prepared: PreparedUsers = {
        run,
        sessions: await themeCase(run, sharedSeedRoles),
        failed: false,
      }
      let finished = false
      try {
        await use(prepared)
        finished = true
      } finally {
        if (finished && !prepared.failed) await cleanupUsers(run, false)
      }
    },
    { scope: 'worker', timeout: 240_000 },
  ],
  siteApps: [['community', 'workspace'], { option: true, scope: 'worker' }],
  sites: [
    async ({ siteApps }, use) => {
      const origins = {} as Sites
      for (const app of ['community', 'workspace'] as const) {
        if (process.env.CI === 'true') {
          origins[app] = new URL(process.env[`E2E_${app.toUpperCase()}_URL`]!).origin
        } else {
          if (siteApps.includes(app)) await hub('start', app)
          origins[app] = new URL(await hub('url', app)).origin
        }
      }
      await use(origins)
    },
    { scope: 'worker', timeout: 240_000 },
  ],

  users: async ({ browser, sites, seedRoles, sharedUsers, sharedSeedRoles }, use, testInfo) => {
    const run = sharedUsers?.run ?? `e2e-${randomUUID().slice(0, 12)}`
    testInfo.annotations.push({ type: 'seed run', description: run })
    const contexts: BrowserContext[] = []
    const requestEvidence: (() => Promise<void>)[] = []
    let member: MemberIdentity | undefined
    try {
      if (sharedUsers && seedRoles.some((role) => !sharedSeedRoles!.includes(role)))
        throw new Error('Shared Seed roles must include every declared test role')
      const sessions =
        sharedUsers?.sessions ?? (await observe('fixture.seed', () => themeCase(run, seedRoles)))
      const signIn = async (page: Page, role: Role, sharedAuth = false) => {
        assertPreparedRole(role, seedRoles)
        const context = page.context()
        if (!contexts.includes(context)) throw new Error('Cannot sign in outside the Seed run')
        const ciSharedAuth = sharedAuth && process.env.CI === 'true'
        if (ciSharedAuth) ciSeedDatabase()
        const prepared = sessions.get(role)
        const session = await observe('fixture.login', () =>
          prepared && Date.parse(prepared.accessExpiresAt) > Date.now()
            ? measureSeed(run, 'session.reuse', () => Promise.resolve(prepared))
            : seed<ThemeSession>(run, 'user', 'login', '--as', role),
        )
        sessions.set(role, session)
        const { accessToken } = session
        if (sharedAuth) {
          const domain = ciSharedAuth
            ? '.groupher.localhost'
            : await (await import('./local-shared-auth')).sharedLocalCookieDomain(sites)
          const scope = { domain, path: '/' }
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
          if (sharedUsers) throw new Error('Shared read fixtures cannot change permissions')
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
          if (sharedUsers && role === 'member')
            throw new Error('Shared read fixtures cannot create members')
          if (role === 'member' && !member) {
            const created = await observe('fixture.member', () =>
              seed<MemberIdentity[]>(run, 'user', 'create', '--alias', role),
            )
            if (created.length !== 1 || created[0].alias !== role)
              throw new Error('Expected exactly one member in this Seed run')
            member = created[0]
            if (process.env.CI !== 'true') {
              const { localMemberId } = await import('./local-member')
              member = { ...member, id: await localMemberId(run, member.login) }
            }
          }
          const context = await browser.newContext({ colorScheme: 'light' })
          contexts.push(context)
          requestEvidence.push(observeRequestOrigins(context))
          const page = await context.newPage()
          await signIn(page, role, sharedAuth)
          return page
        },
      })
    } finally {
      if (sharedUsers && testInfo.status !== 'passed') sharedUsers.failed = true
      try {
        await Promise.all(requestEvidence.map((flush) => flush()))
        await flushNotifications()
        await observe('fixture.context-close', () =>
          Promise.all(contexts.map((context) => context.close())),
        )
      } catch (error) {
        if (sharedUsers) sharedUsers.failed = true
        throw error
      }
      if (!sharedUsers && testInfo.status === 'passed') await cleanupUsers(run)
    }
  },
})
async function cleanupUsers(run: string, testScope = true) {
  const measured = testScope
    ? observe
    : async <T>(_stage: string, action: () => Promise<T>) => action()
  await measured('fixture.cleanup-preview', () => seed(run, 'cleanup', 'run'))
  const cleanup = await measured('fixture.cleanup-apply', () =>
    seed<{ status: string }>(run, 'cleanup', 'run', '--apply'),
  )
  if (cleanup.status !== 'cleaned') throw new Error('Seed fixture cleanup incomplete')
}
export { expect } from '@playwright/test'
