'use client'

import { ALIAS_TABS, DSB_COVERS } from '~/const/route'
import VIEW from '~/const/view'
import useDsbCrumbItems from '~/hooks/useDsbCrumbItems'
import useDsbTabs from '~/hooks/useDsbTabs'
import useTrans from '~/hooks/useTrans'
import type { TCrumbConfig } from '~/spec'
import Tabs from '~/ui/Switcher/Tabs'
import Portal from '~/unit/DsbThread/Portal'
import useSalon, { cn } from '~/unit/DsbThread/salon'
import useWorkspaceMenuAccess from '~/unit/DsbThread/SideMenu/useWorkspaceMenuAccess'

const seg = ALIAS_TABS.segment
const CRUMB_CONFIG = {
  title: 'dsb.settings.title',
  seg,
  toSeg: DSB_COVERS.SETTINGS,
  children: [
    { title: 'dsb.crumb.alias.thread', seg },
    { title: 'dsb.crumb.alias.kanban', seg: `${seg}/kanban` },
    { title: 'common.other', seg: `${seg}/others` },
  ],
} satisfies TCrumbConfig

export default function Layout({ children }) {
  const s = useSalon()
  const { canAccess } = useWorkspaceMenuAccess()
  const { items, activeTab } = useDsbTabs(ALIAS_TABS, canAccess)
  const crumbItems = useDsbCrumbItems(CRUMB_CONFIG)
  const { t } = useTrans()

  return (
    <div className={cn(s.content, 'w-1/2')}>
      <Portal
        title={t('dsb.portal.alias.title')}
        desc={t('dsb.portal.alias.desc')}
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
