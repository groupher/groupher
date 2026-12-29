import * as Icon from '@groupher/icons/site'

import useTrans from '~/hooks/useTrans'
import { Link } from '~/platform'

import { WORKSPACE_TABS, type WorkspaceTab } from '../constant'
import useSalon from './salon/workspace_tabs'

const ICONS = {
  home: Icon.ChartBar,
  cms: Icon.Article,
  insights: Icon.Pulse,
  settings: Icon.GearFine,
}

type TProps = {
  active: WorkspaceTab
  targets: Partial<Record<WorkspaceTab, string>>
  compact?: boolean
}

export default function WorkspaceTabs({ active, targets, compact = false }: TProps) {
  const { t } = useTrans()
  const s = useSalon(compact)
  return (
    <nav className={s.wrapper} aria-label={t('dsb.community_brief.dashboard')}>
      {WORKSPACE_TABS.map((tab) => {
        const href = targets[tab]
        if (!href) return null
        const TabIcon = ICONS[tab]
        const label = t(`dsb.workspace.${tab}`)
        return (
          <Link
            key={tab}
            href={href}
            navigation='router'
            aria-label={label}
            aria-current={active === tab ? 'page' : undefined}
            className={s.tab(active === tab)}
          >
            <TabIcon className={s.icon} />
            {!compact && active === tab ? (
              <span>{label}</span>
            ) : (
              <span className={s.tooltip} aria-hidden>
                {label}
              </span>
            )}
          </Link>
        )
      })}
    </nav>
  )
}
