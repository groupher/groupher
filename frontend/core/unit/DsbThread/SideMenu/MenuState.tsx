'use client'

import { AnimatePresence, domAnimation, LazyMotion, m } from 'motion/react'
import { type ReactNode, useEffect, useRef, useState } from 'react'

import { WORKSPACE_PERSONAL_ENTRIES, WORKSPACE_PLANNED_ENTRIES } from '~/const/workspace'
import useCommunity from '~/stores/community/hooks'
import { useDsbShellUi } from '~/stores/dsbShellUi'
import Sticky from '~/ui/Sticky'

import { DASHBOARD_SIDE_MENU_STICKY_OFFSET, MENU, MENU_VIEW, SETTINGS_MENU } from '../constant'
import { getMenuDirection, menuVariants } from './animation'
import Group from './Group'
import {
  menuViewForPath,
  updateReturnPaths,
  resolveReturnPath,
  type ReturnPaths,
  workspaceFallbackHref,
} from './navigation'
import useSalon from './salon'
import ThreadMenu from './ThreadMenu'
import { isThreadMenuView } from './ThreadMenu/registry'
import useConfirmedWorkspaceLocation, {
  useConfirmedWorkspaceRouteStatus,
} from './useConfirmedWorkspaceLocation'
import useWorkspaceMenuAccess from './useWorkspaceMenuAccess'
import WorkspaceMenuLink from './WorkspaceMenuLink'

// The community header is h-16 and the content row starts after mt-7 (92px).
const WORKSPACE_MENU_TOP = 92
const WORKSPACE_MENU_BOTTOM = 16

export default function MenuState({ platformEntry }: { platformEntry?: ReactNode }) {
  const { pathname, href, searchStr } = useConfirmedWorkspaceLocation()
  const { slug } = useCommunity()
  const { submenuCollapsed, setSubmenuCollapsed } = useDsbShellUi()
  const menuView = menuViewForPath(pathname)
  const routeStatus = useConfirmedWorkspaceRouteStatus()
  const previous = useRef<{ href: string; view: MENU_VIEW } | null>(null)
  const [returnPaths, setReturnPaths] = useState<ReturnPaths>({})
  const threadMenuVisible = isThreadMenuView(menuView)
  const settings = menuView === MENU_VIEW.SETTINGS
  const collapsed = threadMenuVisible && submenuCollapsed
  const s = useSalon({ collapsed })
  const direction = getMenuDirection(menuView)
  const { canAccess, defaultPath } = useWorkspaceMenuAccess()
  const explicitReturn = returnPaths[MENU_VIEW.SETTINGS] ?? null
  const settingsBack = resolveReturnPath(
    [explicitReturn, defaultPath ? workspaceFallbackHref(slug, defaultPath, searchStr) : null],
    slug,
    MENU_VIEW.SETTINGS,
    canAccess,
  )

  useEffect(() => {
    if (routeStatus === 'pending') return
    if (routeStatus === 'invalid') {
      previous.current = null
      setReturnPaths({})
      return
    }
    const source = previous.current
    const next = { href, view: menuView }
    previous.current = next
    if (source) setReturnPaths((paths) => updateReturnPaths(paths, source, next))
    if (menuView === MENU_VIEW.MAIN) setSubmenuCollapsed(false)
  }, [href, menuView, routeStatus, setSubmenuCollapsed])

  return (
    <div className={s.wrapper}>
      <Sticky offsetTop={collapsed ? DASHBOARD_SIDE_MENU_STICKY_OFFSET : WORKSPACE_MENU_TOP}>
        <div
          className={s.menuStack}
          style={
            collapsed
              ? undefined
              : { height: `calc(100dvh - ${WORKSPACE_MENU_TOP + WORKSPACE_MENU_BOTTOM}px)` }
          }
        >
          <LazyMotion features={domAnimation}>
            <AnimatePresence initial={false} custom={direction}>
              <m.div
                key={menuView}
                className={s.menuLayer}
                custom={direction}
                variants={menuVariants}
                initial='initial'
                animate='animate'
                exit='exit'
                transition={{ duration: 0.16, ease: 'easeOut' }}
              >
                <div className={s.menuContent}>
                  {threadMenuVisible ? (
                    <ThreadMenu
                      activeSlug={null}
                      collapsed={submenuCollapsed}
                      collapsedClassName={s.collapsedRail}
                      onCollapse={() => setSubmenuCollapsed(true)}
                      onExpand={() => setSubmenuCollapsed(false)}
                      returnTo={
                        returnPaths[menuView] ?? workspaceFallbackHref(slug, 'cms', searchStr)
                      }
                      view={menuView}
                    />
                  ) : (
                    <>
                      {settings
                        ? settingsBack && (
                            <WorkspaceMenuLink title='dsb.settings.back' href={settingsBack} back />
                          )
                        : canAccess('overview') && (
                            <WorkspaceMenuLink title='dsb.settings.home' section='overview' />
                          )}
                      {!settings &&
                        WORKSPACE_PERSONAL_ENTRIES.filter(({ section }) => canAccess(section)).map(
                          ({ section, title }) => (
                            <WorkspaceMenuLink key={section} title={title} section={section} />
                          ),
                        )}
                      {Object.entries(settings ? SETTINGS_MENU : MENU).map(([key, group]) => (
                        <Group key={key} group={group} />
                      ))}
                      {!settings &&
                        WORKSPACE_PLANNED_ENTRIES.filter(({ section }) => canAccess(section)).map(
                          ({ section, title }) => (
                            <WorkspaceMenuLink key={section} title={title} section={section} />
                          ),
                        )}
                    </>
                  )}
                  {!collapsed && platformEntry}
                </div>
                {!settings && !collapsed && canAccess('settings') && (
                  <div className={s.footer}>
                    <WorkspaceMenuLink title='dsb.settings.title' section='settings' />
                  </div>
                )}
              </m.div>
            </AnimatePresence>
          </LazyMotion>
        </div>
      </Sticky>
      {collapsed && platformEntry}
    </div>
  )
}
