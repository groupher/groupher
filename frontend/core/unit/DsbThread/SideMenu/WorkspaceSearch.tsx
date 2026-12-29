import * as Icon from '@groupher/icons/site'
import { useState } from 'react'

import useTrans from '~/hooks/useTrans'
import Tooltip from '~/ui/Tooltip'

import { CMS_MENU, HOME_MENU, INSIGHTS_MENU, SETTINGS_MENU } from '../constant'
import { resolveMenuTarget } from './navigation'
import useSalon from './salon/workspace_search'
import useWorkspaceMenuAccess from './useWorkspaceMenuAccess'
import WorkspaceMenuLink from './WorkspaceMenuLink'

const ENTRIES = [
  { title: 'monitor.overview', slug: 'overview' },
  { title: 'dsb.workspace.favorites', slug: 'favorites' },
  { title: 'dsb.workspace.all_communities', slug: 'communities' },
  ...Object.values({ ...HOME_MENU, ...CMS_MENU, ...INSIGHTS_MENU, ...SETTINGS_MENU }).flatMap(
    (group) => group.children,
  ),
] as const

export default function WorkspaceSearch({ compact = false }: { compact?: boolean }) {
  const { t } = useTrans()
  const { canAccess } = useWorkspaceMenuAccess()
  const [query, setQuery] = useState('')
  const s = useSalon(compact)
  const matches = ENTRIES.flatMap((entry) => {
    const path = resolveMenuTarget(entry.slug, canAccess)
    return path && t(entry.title).toLowerCase().includes(query.trim().toLowerCase())
      ? [{ ...entry, path }]
      : []
  })

  return (
    <Tooltip
      accessibleContent
      trigger='click'
      placement='bottom-start'
      portalToBody
      content={
        <div className={s.panel}>
          <input
            className={s.input}
            aria-label={t('dsb.workspace.search')}
            placeholder={t('dsb.workspace.search')}
            value={query}
            onChange={(event) => setQuery(event.target.value)}
          />
          <div className={s.results}>
            {matches.map(({ title, path }) => (
              <WorkspaceMenuLink key={path} title={title} section={path} />
            ))}
          </div>
        </div>
      }
      onHide={() => setQuery('')}
    >
      <button type='button' className={s.button} aria-label={t('dsb.workspace.search')}>
        <Icon.MagnifyingGlass className={s.icon} />
        {!compact && t('dsb.workspace.search')}
      </button>
    </Tooltip>
  )
}
