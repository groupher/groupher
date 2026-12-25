import VIEW from '~/const/view'
import useDsbTabs, { type TDsbTabs } from '~/hooks/useDsbTabs'
import Tabs from '~/ui/Switcher/Tabs'
import useSalon from '~/unit/DsbThread/salon'
import useWorkspaceMenuAccess from '~/unit/DsbThread/SideMenu/useWorkspaceMenuAccess'

const LAYOUT_TABS: TDsbTabs = {
  segment: '',
  items: [
    { title: 'dsb.workspace.general', slug: 'general', segment: 'appearance', path: 'appearance' },
    { title: 'dsb.appearance.post', slug: 'post', segment: 'post/layout', path: 'post/layout' },
    {
      title: 'dsb.appearance.kanban',
      slug: 'kanban',
      segment: 'kanban/layout',
      path: 'kanban/layout',
    },
    {
      title: 'dsb.appearance.changelog',
      slug: 'changelog',
      segment: 'changelog/layout',
      path: 'changelog/layout',
    },
    { title: 'dsb.appearance.doc', slug: 'doc', segment: 'doc/layout/cover', path: 'doc/layout' },
  ],
}

export default function SettingsLayoutTabs() {
  const s = useSalon()
  const { canAccess } = useWorkspaceMenuAccess()
  const { items, activeTab } = useDsbTabs(LAYOUT_TABS, canAccess)

  return (
    <div className={s.banner}>
      <div className={s.tabs}>
        <Tabs items={items} activeKey={activeTab} view={VIEW.DESKTOP} noAnimation />
      </div>
    </div>
  )
}
