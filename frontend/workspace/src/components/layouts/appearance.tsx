'use client'

import { useLocation } from '@tanstack/react-router'

import { APPEARANCE_TABS, DSB_APPEARANCE_ROUTE, DSB_COVERS } from '~/const/route'
import VIEW from '~/const/view'
import useDsbCrumbItems from '~/hooks/useDsbCrumbItems'
import useDsbTabs from '~/hooks/useDsbTabs'
import useTrans from '~/hooks/useTrans'
import type { TCrumbConfig } from '~/spec'
import Tabs from '~/ui/Switcher/Tabs'
import Portal from '~/unit/DsbThread/Portal'
import useSalon from '~/unit/DsbThread/salon'
import useWorkspaceMenuAccess from '~/unit/DsbThread/SideMenu/useWorkspaceMenuAccess'

import SettingsLayoutTabs from './_shared/SettingsLayoutTabs'

const seg = APPEARANCE_TABS.segment
const CRUMB_CONFIG = {
  title: 'dsb.settings.title',
  seg,
  toSeg: DSB_COVERS.SETTINGS,
  children: [
    { title: 'dsb.crumb.appearance.layout', seg },
    { title: 'dsb.crumb.appearance.theme', seg: `${seg}/${DSB_APPEARANCE_ROUTE.THEME}` },
    { title: 'dsb.crumb.appearance.wallpaper', seg: `${seg}/${DSB_APPEARANCE_ROUTE.WALLPAPER}` },
  ],
} satisfies TCrumbConfig

export default function Layout({ children }) {
  const s = useSalon()
  const { canAccess } = useWorkspaceMenuAccess()
  const { pathname } = useLocation()
  const isGeneralLayout = pathname.replace(/\/$/, '').endsWith('/appearance')
  const { items, activeTab } = useDsbTabs(
    {
      ...APPEARANCE_TABS,
      items: APPEARANCE_TABS.items.filter(({ slug }) => slug !== DSB_APPEARANCE_ROUTE.LAYOUT),
    },
    canAccess,
  )
  const { t } = useTrans()
  const crumbItems = useDsbCrumbItems(CRUMB_CONFIG)

  return (
    <div className={s.content}>
      <Portal
        title={t(isGeneralLayout ? 'dsb.appearance.layout' : 'dsb.portal.appearance.title')}
        desc={t('dsb.portal.appearance.desc')}
        withDivider={false}
        crumbItems={crumbItems}
      />
      {isGeneralLayout ? (
        <SettingsLayoutTabs />
      ) : (
        <div className={s.banner}>
          <div className={s.tabs}>
            <Tabs items={items} activeKey={activeTab} view={VIEW.DESKTOP} noAnimation />
          </div>
        </div>
      )}

      {children}
    </div>
  )
}
