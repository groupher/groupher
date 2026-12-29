import { useQueryClient, type QueryClient } from '@tanstack/react-query'
import { Outlet, createFileRoute, redirect } from '@tanstack/react-router'
import CommunityBoundary from '@workspace/components/CommunityBoundary'
import RouteError from '@workspace/components/RouteError'
import WorkspaceShell from '@workspace/components/WorkspaceShell'
import { loadCommunity } from '@workspace/server/community'
import { loadLocale } from '@workspace/server/locale'
import { authorizeWorkspaceRoute } from '@workspace/server/workspace-access'
import { validateCommunitySearch } from '@workspace/utils/route-search'
import { useState } from 'react'

import { communityQueries, dsbQueries, wallpaperQueries } from '~/query'
import { viewerQueryKeys } from '~/query/key'

export const Route = createFileRoute('/$community')({
  staleTime: 300_000,
  errorComponent: RouteError,
  validateSearch: validateCommunitySearch,
  loaderDeps: ({ search }) => ({
    lang: search.lang,
    mode: search.mode,
  }),
  beforeLoad: async ({ context, params, location, search }) => {
    const communityRoot = `/${params.community}`
    const section = location.pathname.slice(communityRoot.length).replace(/^\/+|\/+$/g, '')
    const { defaultSection, facts, threadEntry, account } = await authorizeWorkspaceRoute({
      data: { community: params.community, section, mode: search.mode },
    })
    seedGateFacts(context.queryClient, params.community, facts)
    if (!section || threadEntry) {
      throw redirect({
        href:
          communityRoot +
          '/' +
          (threadEntry ?? defaultSection) +
          location.href.slice(location.pathname.length),
      })
    }
    return { workspaceAccount: account, workspaceFacts: facts }
  },
  loader: async ({ context, deps, params }) => {
    const communityPromise = loadCommunity({ data: { community: params.community, ...deps } })
    const localePromise = deps.lang
      ? loadLocale({ data: { lang: deps.lang, routeOverride: true } })
      : null
    const [data, routeLocale] = await Promise.all([
      communityPromise,
      localePromise ?? Promise.resolve(null),
    ])

    const [locale] = await Promise.all([
      routeLocale ?? loadLocale({ data: { lang: data.dashboard.locale, routeOverride: false } }),
      context.queryClient.ensureQueryData(
        communityQueries.slug(params.community, () => data.community),
      ),
      context.queryClient.ensureQueryData(dsbQueries.slug(params.community, () => data.dashboard)),
      context.queryClient.ensureQueryData(
        wallpaperQueries.slug(params.community, () => data.wallpaper),
      ),
    ])

    return {
      data: {
        community: params.community,
        demoMode: data.demoMode,
      },
      head: {
        title: data.dashboard.ogTitle || data.dashboard.title || 'Groupher Workspace',
        themeCssText: data.themeCssText,
      },
      locale,
    }
  },
  head: ({ loaderData }) => ({
    meta: [
      {
        title: loaderData?.head.title || 'Groupher Workspace',
      },
    ],
    styles: loaderData?.head.themeCssText ? [{ children: loaderData.head.themeCssText }] : [],
  }),
  component: CommunityLayout,
})

function CommunityLayout() {
  const { data, locale } = Route.useLoaderData()
  const { workspaceAccount, workspaceFacts } = Route.useRouteContext()
  const queryClient = useQueryClient()
  const login = workspaceAccount.user?.login
  // Router context carries the verified request-local facts across SSR hydration,
  // while the shared QueryClient excludes all private viewer keys from dehydration.
  useState(() => {
    if (login && workspaceFacts?.accountScope === `user:${encodeURIComponent(login)}`) {
      seedGateFacts(queryClient, data.community, workspaceFacts, true)
    }
  })

  return (
    <CommunityBoundary
      key={data.community}
      account={workspaceAccount}
      community={data.community}
      locale={locale}
    >
      <WorkspaceShell data={data}>
        <Outlet />
      </WorkspaceShell>
    </CommunityBoundary>
  )
}

type WorkspaceFacts = Awaited<ReturnType<typeof authorizeWorkspaceRoute>>['facts']

const seedGateFacts = (
  queryClient: QueryClient,
  community: string,
  facts: WorkspaceFacts,
  initialOnly = false,
): void => {
  if (!facts) return
  const globalKey = viewerQueryKeys.globalPassport(facts.accountScope)
  const communityKey = viewerQueryKeys.communityGateFacts(facts.accountScope, community)
  if (facts.global && (!initialOnly || !queryClient.getQueryState(globalKey))) {
    queryClient.setQueryData(globalKey, facts.global)
  }
  if (!initialOnly || !queryClient.getQueryState(communityKey)) {
    queryClient.setQueryData(communityKey, facts.membership)
  }
}
