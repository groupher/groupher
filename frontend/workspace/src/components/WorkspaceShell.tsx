import { useSuspenseQuery } from '@tanstack/react-query'
import { useLocation } from '@tanstack/react-router'
import { type ReactNode, useEffect, useState } from 'react'

import { GlobalProvider } from '~/app/providers'
import METRIC from '~/const/metric'
import useTrans from '~/hooks/useTrans'
import { Q } from '~/query'
import useAccount from '~/stores/account/hooks'
import DsbShellProvider from '~/stores/dsbShell/provider'
import { MetricProvider } from '~/stores/metric'
import CommunityDigest from '~/unit/CommunityDigest/DsbLayout'
import { SideMenu } from '~/unit/DsbThread'
import PendingSaveNotice from '~/unit/DsbThread/PendingSaveNotice'
import NavigationSessionProvider from '~/unit/DsbThread/SideMenu/NavigationSession'

import { clearAuthRouteRecoveryAttempt } from '../utils/auth-route-recovery'
import DsbProjectionProvider from './DsbProjectionProvider'
import PlatformInsightsLink from './PlatformInsightsLink'
import WallpaperEditorBoundary from './WallpaperEditorBoundary'
import WorkspaceNavigationGuard from './WorkspaceNavigationGuard'

type TProps = {
  children: ReactNode
  data: {
    community: string
    demoMode: boolean
  }
}

export default function WorkspaceShell({ children, data }: TProps) {
  const { accountScope } = useAccount()
  const { t } = useTrans()
  const [menuOpen, setMenuOpen] = useState(false)
  const importing = useLocation({
    select: (location) => location.pathname.replace(/\/$/, '').endsWith('/doc/import'),
  })
  const monitoring = useLocation({
    select: (location) => location.pathname.split('/')[2] === 'monitoring',
  })
  const { data: dashboard } = useSuspenseQuery(Q.dsb.slug(data.community))
  const { data: wallpaper } = useSuspenseQuery(Q.wallpaper.slug(data.community))
  useEffect(() => {
    clearAuthRouteRecoveryAttempt(window.location.href)
  }, [])

  const shellContent = (
    <WallpaperEditorBoundary
      community={data.community}
      dashboard={dashboard}
      demoMode={data.demoMode}
      wallpaper={wallpaper}
    >
      <GlobalProvider authLoginModal={false}>
        <div
          className='column-center min-h-full w-full justify-start'
          data-demo-mode={data.demoMode}
        >
          <div
            className={
              monitoring
                ? 'relative w-full px-4 transition-all duration-150 ease-out lg:pr-16 lg:pl-20 xl:pr-20'
                : importing
                  ? 'md:container-workspace relative w-full min-w-0 px-4'
                  : 'container-workspace relative w-full transition-all duration-150 ease-out'
            }
          >
            <CommunityDigest monitoring={monitoring} compactImport={importing} />

            {importing && (
              <button
                type='button'
                className='mt-3 py-2 text-sm md:hidden'
                aria-expanded={menuOpen}
                onClick={() => setMenuOpen((open) => !open)}
              >
                {t('dsb.workspace.navigation')}
              </button>
            )}
            <div
              className={
                importing
                  ? 'column mt-3 min-h-screen w-full min-w-0 md:mt-7 md:flex-row'
                  : 'row mt-7 min-h-screen w-full'
              }
            >
              <div
                className={`${monitoring ? 'hidden lg:block ' : importing && !menuOpen ? 'hidden md:block ' : ''}shrink-0 self-stretch overflow-visible transition-all duration-150 ease-out`}
              >
                <SideMenu
                  platformEntry={
                    <PlatformInsightsLink className='row-center text-digest h-8 pl-7 text-sm no-underline hover:underline' />
                  }
                />
              </div>
              <div className='column min-w-0 grow items-center bg-transparent'>
                {/* Global: a blocked theme or pagination save must stay recoverable on its own page. */}
                <PendingSaveNotice />
                {children}
              </div>
            </div>
          </div>
        </div>
      </GlobalProvider>
    </WallpaperEditorBoundary>
  )

  return (
    <MetricProvider value={METRIC.WORKSPACE}>
      <DsbShellProvider
        key={`${data.community}:${data.demoMode ? 'demo' : 'live'}`}
        community={data.community}
        demoMode={data.demoMode}
        initialData={dashboard}
      >
        <DsbProjectionProvider initialData={dashboard}>
          <NavigationSessionProvider key={`${data.community}:${accountScope}:${data.demoMode}`}>
            <WorkspaceNavigationGuard />
            {shellContent}
          </NavigationSessionProvider>
        </DsbProjectionProvider>
      </DsbShellProvider>
    </MetricProvider>
  )
}
