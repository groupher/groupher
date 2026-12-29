import { QueryClient } from '@tanstack/react-query'
import { beforeEach, describe, expect, it, vi } from 'vitest'

import { Route } from './route'

const mocks = vi.hoisted(() => ({
  loadCommunity: vi.fn(),
  loadLocale: vi.fn(),
  authorizeWorkspaceRoute: vi.fn(),
}))

vi.mock('@workspace/server/community', () => ({ loadCommunity: mocks.loadCommunity }))
vi.mock('@workspace/server/locale', () => ({ loadLocale: mocks.loadLocale }))
vi.mock('@workspace/server/workspace-access', () => ({
  authorizeWorkspaceRoute: mocks.authorizeWorkspaceRoute,
}))
vi.mock('@workspace/components/CommunityBoundary', () => ({ default: () => null }))
vi.mock('@workspace/components/WorkspaceShell', () => ({ default: () => null }))
vi.mock('@workspace/components/RouteError', () => ({ default: () => null }))

const communityData = {
  account: { loading: false, user: null },
  community: { slug: 'home' },
  dashboard: { locale: 'en', title: 'Home', ogTitle: null },
  wallpaper: {},
  themeCssText: '',
  demoMode: false,
}

describe('Workspace community route loader', () => {
  beforeEach(() => {
    mocks.loadCommunity.mockReset()
    mocks.loadLocale.mockReset()
    mocks.authorizeWorkspaceRoute.mockReset()
    mocks.loadLocale.mockImplementation(async ({ data }) => ({ locale: data.lang }))
  })

  it('rejects direct protected routes in beforeLoad before starting the shell loader', async () => {
    mocks.authorizeWorkspaceRoute.mockRejectedValue(new Error('permission denied'))
    const beforeLoad = Route.options.beforeLoad as unknown as (
      input: Record<string, unknown>,
    ) => Promise<void>
    await expect(
      beforeLoad({
        params: { community: 'home' },
        location: { pathname: '/home/monitoring/api', href: '/home/monitoring/api' },
        search: {},
      }),
    ).rejects.toThrow('permission denied')
    expect(mocks.authorizeWorkspaceRoute).toHaveBeenCalledWith({
      data: { community: 'home', section: 'monitoring/api', mode: undefined },
    })
    expect(mocks.loadCommunity).not.toHaveBeenCalled()
  })

  it('redirects the community root to the permitted default and seeds only the verified account', async () => {
    mocks.authorizeWorkspaceRoute.mockResolvedValue({
      defaultSection: 'settings',
      facts: {
        accountScope: 'user:alice',
        global: { isRoot: false, permissions: [] },
        membership: { isLord: false, permissions: ['DASHBOARD_THEME_UPDATE'] },
      },
    })
    const queryClient = new QueryClient()
    const beforeLoad = Route.options.beforeLoad as unknown as (
      input: Record<string, unknown>,
    ) => Promise<void>
    await expect(
      beforeLoad({
        context: { queryClient },
        params: { community: 'home' },
        location: { pathname: '/home/', href: '/home/?lang=zh#details' },
        search: { lang: 'zh' },
      }),
    ).rejects.toMatchObject({ options: { href: '/home/settings?lang=zh#details' } })
    expect(
      queryClient.getQueryData(['viewer', 'user:alice', 'community-gate-facts', 'home']),
    ).toEqual({
      isLord: false,
      permissions: ['DASHBOARD_THEME_UPDATE'],
    })
    expect(
      queryClient.getQueryData(['viewer', 'user:bob', 'community-gate-facts', 'home']),
    ).toBeUndefined()
  })

  it('starts an explicit locale load before the community request resolves', async () => {
    let resolveCommunity: ((data: typeof communityData) => void) | undefined
    mocks.loadCommunity.mockReturnValue(
      new Promise((resolve) => {
        resolveCommunity = resolve
      }),
    )
    const queryClient = new QueryClient()
    const load = Route.options.loader as unknown as (input: {
      context: { queryClient: QueryClient }
      deps: { lang?: string; mode?: string }
      params: { community: string }
    }) => Promise<{ locale: { locale: string } }>

    const resultPromise = load({
      context: { queryClient },
      deps: { lang: 'zh' },
      params: { community: 'home' },
    })

    expect(mocks.loadLocale).toHaveBeenCalledWith({
      data: { lang: 'zh', routeOverride: true },
    })
    resolveCommunity?.(communityData)
    await expect(resultPromise).resolves.toMatchObject({ locale: { locale: 'zh' } })
  })

  it('observes an explicit locale failure while the community request is pending', async () => {
    mocks.loadCommunity.mockReturnValue(new Promise(() => undefined))
    mocks.loadLocale.mockRejectedValue(new Error('locale load failed'))
    const load = Route.options.loader as unknown as (input: {
      context: { queryClient: QueryClient }
      deps: { lang?: string; mode?: string }
      params: { community: string }
    }) => Promise<unknown>

    const resultPromise = load({
      context: { queryClient: new QueryClient() },
      deps: { lang: 'zh' },
      params: { community: 'home' },
    })

    await expect(resultPromise).rejects.toThrow('locale load failed')
  })

  it('loads the dashboard locale after community data when there is no route override', async () => {
    mocks.loadCommunity.mockResolvedValue(communityData)
    const load = Route.options.loader as unknown as (input: {
      context: { queryClient: QueryClient }
      deps: { lang?: string; mode?: string }
      params: { community: string }
    }) => Promise<{ locale: { locale: string } }>

    await load({
      context: { queryClient: new QueryClient() },
      deps: {},
      params: { community: 'home' },
    })

    expect(mocks.loadLocale).toHaveBeenCalledWith({
      data: { lang: 'en', routeOverride: false },
    })
  })
})
