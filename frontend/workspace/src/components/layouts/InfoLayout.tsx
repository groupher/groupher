'use client'

import type { ReactNode } from 'react'

import { DSB_COVERS, INFO_TABS } from '~/const/route'
import VIEW from '~/const/view'
import useDsbCrumbItems from '~/hooks/useDsbCrumbItems'
import useDsbTabs from '~/hooks/useDsbTabs'
import useTrans from '~/hooks/useTrans'
import type { TCrumbConfig } from '~/spec'
import Tabs from '~/ui/Switcher/Tabs'
import Portal from '~/unit/DsbThread/Portal'
import useSalon, { cn } from '~/unit/DsbThread/salon'
import useWorkspaceMenuAccess from '~/unit/DsbThread/SideMenu/useWorkspaceMenuAccess'

const seg = INFO_TABS.segment
const CRUMB_CONFIG = {
  title: 'dsb.settings.title',
  seg,
  toSeg: DSB_COVERS.SETTINGS,
  children: [
    { title: 'dsb.info.basic', seg },
    { title: 'dsb.info.logo', seg: `${seg}/logos` },
    { title: 'dsb.info.social', seg: `${seg}/social` },
    { title: 'common.other', seg: `${seg}/others` },
  ],
} satisfies TCrumbConfig

export default function InfoLayout({ children }: { children: ReactNode }) {
  const s = useSalon()
  const { canAccess } = useWorkspaceMenuAccess()
  const { items, activeTab } = useDsbTabs(INFO_TABS, canAccess)
  const { t } = useTrans()
  const crumbItems = useDsbCrumbItems(CRUMB_CONFIG)

  return (
    <div className={cn(s.content, 'w-2/5')}>
      <Portal
        title={t('dashboard.info.portal.title')}
        desc={t('dashboard.info.portal.desc')}
        crumbItems={crumbItems}
        withDivider={false}
      />

      <div className={s.banner}>
        <div className={s.tabs}>
          <Tabs items={items} activeKey={activeTab} view={VIEW.DESKTOP} noAnimation />
        </div>
      </div>
      {children}
    </div>
  )
}
