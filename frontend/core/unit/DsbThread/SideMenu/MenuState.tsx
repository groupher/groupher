'use client'

import { AnimatePresence, domAnimation, LazyMotion, m } from 'motion/react'
import { type ReactNode, useCallback, useEffect, useLayoutEffect } from 'react'

import useTrans from '~/hooks/useTrans'
import { parseDsbPathname } from '~/platform'
import useCommunity from '~/stores/community/hooks'
import { useDsbShellUi } from '~/stores/dsbShellUi'
import AccountUnit from '~/ui/AccountUnit'
import Sticky from '~/ui/Sticky'

import {
  CMS_MENU,
  HOME_MENU,
  INSIGHTS_MENU,
  MENU_VIEW,
  SETTINGS_MENU,
  WORKSPACE_TABS,
} from '../constant'
import { getMenuDirection, menuVariants } from './animation'
import { runBeforeDashboardBack } from './beforeBack'
import Group from './Group'
import {
  menuViewForPath,
  isWorkspaceTabHref,
  workspaceTabForPath,
  resolveTabHref,
  updateReturnPaths,
  resolveReturnPath,
  workspaceFallbackHref,
} from './navigation'
import { useNavigationSession } from './NavigationSession'
import useSalon from './salon'
import ThreadMenu from './ThreadMenu'
import { isThreadMenuView } from './ThreadMenu/registry'
import useConfirmedWorkspaceLocation, {
  useConfirmedWorkspaceRouteStatus,
} from './useConfirmedWorkspaceLocation'
import useWorkspaceMenuAccess from './useWorkspaceMenuAccess'
import WorkspaceMenuLink from './WorkspaceMenuLink'
import WorkspaceSearch from './WorkspaceSearch'
import WorkspaceTabs from './WorkspaceTabs'

// The community header is h-16 and the content row starts after mt-7 (92px).
const WORKSPACE_MENU_TOP = 92
const WORKSPACE_MENU_BOTTOM = 16

export default function MenuState({ platformEntry }: { platformEntry?: ReactNode }) {
  const { pathname, href, searchStr } = useConfirmedWorkspaceLocation()
  const { slug } = useCommunity()
  const { t } = useTrans()
  const { setSubmenuCollapsed } = useDsbShellUi()
  const menuView = menuViewForPath(pathname)
  const routeStatus = useConfirmedWorkspaceRouteStatus()
  const { session, setSession, recordCmsRoute, getScrollPosition, recordScrollPosition } =
    useNavigationSession()
  const { returnPaths, tabPaths, folds } = session
  const threadMenuVisible = isThreadMenuView(menuView)
  const section = parseDsbPathname(pathname)?.segments.join('/') ?? ''
  const communityPicker = section === 'communities'
  const tab = communityPicker ? session.activeTab : workspaceTabForPath(pathname)
  const scrollKey = `${tab}:${menuView}`
  const groups = {
    home: HOME_MENU,
    cms: CMS_MENU,
    insights: INSIGHTS_MENU,
    settings: SETTINGS_MENU,
  }[tab]
  const collapsed = threadMenuVisible && session.cmsCollapsed
  const s = useSalon({ collapsed })
  const direction = getMenuDirection(menuView)
  const { canAccess, defaultPath, ready } = useWorkspaceMenuAccess()
  const targets = Object.fromEntries(
    WORKSPACE_TABS.map((item) => [
      item,
      resolveTabHref(item, tabPaths[item], slug, searchStr, canAccess),
    ]),
  )
  const restoreScroll = useCallback(
    (node: HTMLDivElement | null) => {
      if (node) node.scrollTop = getScrollPosition(scrollKey)
    },
    [scrollKey, getScrollPosition],
  )

  useLayoutEffect(() => {
    setSubmenuCollapsed(collapsed)
  }, [collapsed, setSubmenuCollapsed])

  // Commit the confirmed address before the next tab can be clicked.
  useLayoutEffect(() => {
    if (routeStatus !== 'valid' || !ready || communityPicker || !canAccess(section)) return
    const next = { href, view: menuView }
    const source = tab === 'cms' ? recordCmsRoute(next) : null
    setSession((state) => {
      const returnPaths =
        tab === 'cms' && source
          ? state.activeTab !== 'cms' && state.tabPaths.cms !== href
            ? {}
            : updateReturnPaths(state.returnPaths, source, next)
          : state.returnPaths
      if (
        state.activeTab === tab &&
        state.tabPaths[tab] === href &&
        state.returnPaths === returnPaths
      )
        return state
      return {
        ...state,
        activeTab: tab,
        tabPaths: { ...state.tabPaths, [tab]: href },
        returnPaths,
      }
    })
  }, [
    href,
    menuView,
    routeStatus,
    tab,
    section,
    communityPicker,
    setSession,
    recordCmsRoute,
    ready,
    canAccess,
  ])

  useEffect(() => {
    if (!ready) return
    setSession((state) => {
      const validTabs = WORKSPACE_TABS.filter((item) =>
        isWorkspaceTabHref(item, state.tabPaths[item], slug, canAccess),
      )
      const tabPaths = Object.fromEntries(validTabs.map((item) => [item, state.tabPaths[item]]))
      const returnPaths = Object.fromEntries(
        Object.entries(state.returnPaths).filter(([view, path]) =>
          resolveReturnPath([path], slug, view as MENU_VIEW, canAccess),
        ),
      )
      if (
        validTabs.length === Object.keys(state.tabPaths).length &&
        Object.keys(returnPaths).length === Object.keys(state.returnPaths).length
      )
        return state
      return { ...state, tabPaths, returnPaths }
    })
  }, [canAccess, ready, setSession, slug])

  return (
    <div className={s.wrapper}>
      <Sticky offsetTop={WORKSPACE_MENU_TOP}>
        <div
          className={s.menuStack}
          style={{ height: `calc(100dvh - ${WORKSPACE_MENU_TOP + WORKSPACE_MENU_BOTTOM}px)` }}
        >
          <div className={s.header}>
            <WorkspaceSearch compact={collapsed} />
            <WorkspaceTabs active={tab} targets={targets} compact={collapsed} />
          </div>
          <LazyMotion features={domAnimation}>
            <AnimatePresence initial={false} custom={direction}>
              <m.div
                key={`${tab}:${menuView}`}
                className={s.menuLayer}
                custom={direction}
                variants={menuVariants}
                initial='initial'
                animate='animate'
                exit='exit'
                transition={{ duration: 0.16, ease: 'easeOut' }}
              >
                <div
                  className={s.menuContent}
                  ref={restoreScroll}
                  onScroll={(event) => {
                    recordScrollPosition(scrollKey, event.currentTarget.scrollTop)
                  }}
                >
                  {threadMenuVisible ? (
                    <ThreadMenu
                      activeSlug={null}
                      collapsed={collapsed}
                      collapsedClassName={s.collapsedRail}
                      onCollapse={() => setSession((state) => ({ ...state, cmsCollapsed: true }))}
                      onExpand={() => setSession((state) => ({ ...state, cmsCollapsed: false }))}
                      returnTo={
                        resolveReturnPath(
                          [
                            returnPaths[menuView] ?? null,
                            workspaceFallbackHref(slug, 'cms', searchStr),
                            defaultPath
                              ? workspaceFallbackHref(slug, defaultPath, searchStr)
                              : null,
                          ],
                          slug,
                          menuView,
                          canAccess,
                        ) ?? null
                      }
                      view={menuView}
                    />
                  ) : (
                    <>
                      {tab === 'home' && canAccess('overview') && (
                        <WorkspaceMenuLink title='monitor.overview' section='overview' />
                      )}
                      {Object.entries(groups).map(([key, group]) => (
                        <Group
                          key={key}
                          group={group}
                          fold={folds[key] ?? group.initFold}
                          onFold={(fold) =>
                            setSession((state) => ({
                              ...state,
                              folds: { ...state.folds, [key]: fold },
                            }))
                          }
                        />
                      ))}
                      {tab === 'home' && canAccess('favorites') && (
                        <WorkspaceMenuLink title='dsb.workspace.favorites' section='favorites' />
                      )}
                    </>
                  )}
                  {!collapsed && platformEntry}
                </div>
              </m.div>
            </AnimatePresence>
          </LazyMotion>
          <div className={s.footer}>
            <AccountUnit
              workspace
              withName={!collapsed}
              beforeLogout={() =>
                // oxlint-disable-next-line no-alert -- Same confirmation as route navigation.
                runBeforeDashboardBack(() => window.confirm(t('dsb.workspace.unsaved_confirm')))
              }
            />
          </div>
        </div>
      </Sticky>
      {collapsed && platformEntry}
    </div>
  )
}
