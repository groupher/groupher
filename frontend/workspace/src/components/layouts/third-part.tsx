'use client'

import { DSB_COVERS, THIRD_PART_TABS } from '~/const/route'
import VIEW from '~/const/view'
import useDsbCrumbItems from '~/hooks/useDsbCrumbItems'
import useDsbTabs from '~/hooks/useDsbTabs'
import useTrans from '~/hooks/useTrans'
import type { TCrumbConfig } from '~/spec'
import Tabs from '~/ui/Switcher/Tabs'
import Portal from '~/unit/DsbThread/Portal'
import useSalon from '~/unit/DsbThread/salon'
import useWorkspaceMenuAccess from '~/unit/DsbThread/SideMenu/useWorkspaceMenuAccess'

const seg = THIRD_PART_TABS.segment
const CRUMB_CONFIG = {
  title: 'dsb.crumb.integrations',
  seg,
  toSeg: DSB_COVERS.INTEGRATIONS,
  children: [
    { title: 'dsb.crumb.analytics', seg },
    { title: 'dsb.third_part.api_tokens', seg: `${seg}/api-tokens` },
    { title: 'dsb.third_part.mcp', seg: `${seg}/mcp-authorizations` },
  ],
} satisfies TCrumbConfig

export default function Layout({ children }) {
  const s = useSalon()
  const { canAccess } = useWorkspaceMenuAccess()
  const { items, activeTab } = useDsbTabs(THIRD_PART_TABS, canAccess)
  const { t } = useTrans()
  const crumbItems = useDsbCrumbItems(CRUMB_CONFIG)

  return (
    <div className={s.content}>
      <Portal
        title={t('dsb.portal.third_part.title')}
        desc={t('dsb.portal.third_part.desc')}
        withDivider={false}
        crumbItems={crumbItems}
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
