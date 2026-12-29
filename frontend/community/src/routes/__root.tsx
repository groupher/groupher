import { loadCommunityRequestContext } from '@community/server/community'
import { loadThemeSeed } from '@community/server/theme'
import {
  HeadContent,
  Outlet,
  Scripts,
  createRootRouteWithContext,
  notFound,
  useRouter,
} from '@tanstack/react-router'

import '../../../core/tailwind/global.css'
import { type ReactNode, useEffect } from 'react'

import { AUTH_DOM_EVENT, AUTH_EVENT, sessionChannel } from '~/auth'
import { prePaintRuntimeSeedScript, prePaintThemeDetectScript } from '~/lib/ssr/script'

import type { TRouterContext } from '../router-context'

export const Route = createRootRouteWithContext<TRouterContext>()({
  loader: async () => {
    const [theme, requestContext] = await Promise.all([
      loadThemeSeed(),
      loadCommunityRequestContext(),
    ])
    return { theme, renderedAt: Date.now(), directOriginPage: requestContext.directOriginPage }
  },
  head: () => ({
    links: [{ rel: 'icon', href: `${import.meta.env.BASE_URL}favicon.ico` }],
    meta: [
      { charSet: 'utf-8' },
      { name: 'viewport', content: 'width=device-width, initial-scale=1' },
    ],
  }),
  component: RootComponent,
  shellComponent: RootDocument,
})

function RootComponent() {
  const { directOriginPage } = Route.useLoaderData()
  const { queryClient } = Route.useRouteContext()
  const router = useRouter()
  useEffect(() => {
    const reset = () => {
      queryClient.clear()
      router.clearCache()
      void router.invalidate()
    }
    const channel = sessionChannel()
    if (channel) {
      channel.onmessage = ({ data }) => {
        if (data?.type === AUTH_EVENT.LOGIN || data?.type === AUTH_EVENT.LOGOUT) reset()
      }
    }
    window.addEventListener(AUTH_DOM_EVENT.LOGOUT, reset)
    return () => {
      channel?.close()
      window.removeEventListener(AUTH_DOM_EVENT.LOGOUT, reset)
    }
  }, [queryClient, router])
  if (directOriginPage) throw notFound()
  return <Outlet />
}

function RootDocument({ children }: { children: ReactNode }) {
  useEffect(() => {
    document.documentElement.dataset.hydrated = 'true'
    return () => {
      delete document.documentElement.dataset.hydrated
    }
  }, [])
  const { theme, renderedAt } = Route.useLoaderData()
  return (
    <html
      lang='en'
      data-theme={theme.theme}
      data-theme-mode={theme.themeMode}
      style={{ colorScheme: theme.theme }}
      suppressHydrationWarning
    >
      <head>
        <script
          dangerouslySetInnerHTML={{
            __html: `${prePaintThemeDetectScript(theme)}\n${prePaintRuntimeSeedScript(renderedAt)}`,
          }}
        />
        <HeadContent />
      </head>
      <body>
        {children}
        <Scripts />
      </body>
    </html>
  )
}
