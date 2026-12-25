'use client'

import { BROADCAST_TABS } from '~/const/route'
import VIEW from '~/const/view'
import useDsbTabs from '~/hooks/useDsbTabs'
import useTrans from '~/hooks/useTrans'
import Tabs from '~/ui/Switcher/Tabs'
import useSalon from '~/unit/DsbThread/Broadcast/salon'
import Portal from '~/unit/DsbThread/Portal'
import useWorkspaceMenuAccess from '~/unit/DsbThread/SideMenu/useWorkspaceMenuAccess'

export default function Layout({ children }) {
  const s = useSalon()
  const { canAccess } = useWorkspaceMenuAccess()
  const { items, activeTab } = useDsbTabs(BROADCAST_TABS, canAccess)
  const { t } = useTrans()

  return (
    <div className={s.wrapper}>
      <div className={s.banner}>
        <Portal
          title={t('dsb.portal.broadcast.title')}
          desc={t('dsb.portal.broadcast.desc')}
          withDivider={false}
        />

        <div className={s.tabs}>
          <Tabs items={items} activeKey={activeTab} view={VIEW.DESKTOP} noAnimation />
        </div>
      </div>

      <div className={s.content}>{children}</div>
    </div>
  )
}
