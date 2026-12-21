'use client'

import type { ReactNode } from 'react'

import { DOC_LAYOUT_TABS, DSB_COVERS, DSB_DOC_ROUTE, DSB_ROUTE } from '~/const/route'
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

const seg = DSB_ROUTE.DOC
const CRUMB_CONFIG = {
  title: 'dsb.settings.title',
  seg,
  toSeg: DSB_COVERS.SETTINGS,
  children: [{ title: 'dsb.crumb.doc.layout', seg: `${seg}/${DSB_DOC_ROUTE.LAYOUT}` }],
} satisfies TCrumbConfig

export default function DsbDocLayoutTabs({ children }: { children: ReactNode }) {
  const s = useSalon()
  const { canAccess } = useWorkspaceMenuAccess()
  const { items, activeTab } = useDsbTabs(DOC_LAYOUT_TABS, canAccess)
  const { t } = useTrans()
  const crumbItems = useDsbCrumbItems(CRUMB_CONFIG)

  return (
    <>
      <Portal
        title={t('dsb.doc.layout')}
        desc={t('dsb.appearance.doc.desc')}
        crumbItems={crumbItems}
        withDivider={false}
      />
      <SettingsLayoutTabs />
      <div className={s.banner}>
        <div className={s.tabs}>
          <Tabs items={items} activeKey={activeTab} view={VIEW.DESKTOP} noAnimation />
        </div>
      </div>

      {children}
    </>
  )
}
