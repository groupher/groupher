import { HeadContent, Outlet, Scripts, createRootRouteWithContext } from '@tanstack/react-router'
import { loadLocale } from '@workspace/server/locale'
import { loadThemeSeed } from '@workspace/server/theme'
import type { ReactNode } from 'react'

import { InitialNowProvider } from '~/hooks/useInitialNow'

import '../../../core/tailwind/global.css'
import { prePaintRuntimeSeedScript, prePaintThemeDetectScript } from '~/lib/ssr/script'
import LocaleStoreProvider from '~/stores/locale/provider'
import ThemeStoreProvider from '~/stores/theme/provider'
import AuthLoginModal from '~/ui/AuthLoginModal'

import type { TRouterContext } from '../router-context'
import { disableSearchIndexing } from '../server/search-index'

export const Route = createRootRouteWithContext<TRouterContext>()({
  loader: async () => {
    const [locale, theme] = await Promise.all([
      loadLocale({ data: {} }),
      loadThemeSeed(),
      disableSearchIndexing(),
    ])
    return { locale, renderedAt: Date.now(), theme }
  },
  head: () => ({
    links: [{ rel: 'icon', href: '/favicon.ico' }],
    meta: [
      { charSet: 'utf-8' },
      {
        name: 'viewport',
        content: 'width=device-width, initial-scale=1',
      },
      {
        name: 'color-scheme',
        content: 'light dark',
      },
      {
        title: 'Groupher Workspace',
      },
      {
        name: 'robots',
        content: 'noindex, nofollow',
      },
    ],
  }),
  component: RootComponent,
  shellComponent: RootDocument,
})

function RootComponent() {
  const { locale, renderedAt, theme } = Route.useLoaderData()

  return (
    <InitialNowProvider initialNow={renderedAt}>
      <LocaleStoreProvider initData={locale}>
        <ThemeStoreProvider initData={theme}>
          <Outlet />
          <AuthLoginModal />
        </ThemeStoreProvider>
      </LocaleStoreProvider>
    </InitialNowProvider>
  )
}

function RootDocument({ children }: Readonly<{ children: ReactNode }>) {
  const { renderedAt, theme } = Route.useLoaderData()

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
          // oxlint-disable-next-line react/no-danger -- Inline pre-paint scripts must run before first render.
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
