import * as Icon from '@groupher/icons/site'

import useTrans from '~/hooks/useTrans'
import { dsbRoutes, Link, resolveDsbRoute } from '~/platform'
import type { TTransKey } from '~/spec'
import useCommunity from '~/stores/community/hooks'

import { activeMenuItem } from './navigation'
import useSalon from './salon/workspace_menu_link'
import useConfirmedWorkspaceLocation from './useConfirmedWorkspaceLocation'

const SECTION_ICON = {
  overview: Icon.ChartBar,
  favorites: Icon.Star,
} as const

type TProps = { title: TTransKey; section: string }

export default function WorkspaceMenuLink({ title, section }: TProps) {
  const { t } = useTrans()
  const { slug } = useCommunity()
  const { pathname, searchStr } = useConfirmedWorkspaceLocation()
  const search = new URLSearchParams(searchStr)
  const active = activeMenuItem(pathname, section)
  const s = useSalon(active)
  const route = dsbRoutes.section({
    community: slug,
    section,
    search: { lang: search.get('lang'), mode: search.get('mode') },
  })
  const MenuIcon = SECTION_ICON[section as keyof typeof SECTION_ICON] ?? Icon.GearFine
  return (
    <Link
      className={s.wrapper}
      navigation='router'
      href={resolveDsbRoute(route, {})}
      aria-current={active ? 'page' : undefined}
    >
      <span className={s.iconBox}>
        <MenuIcon className={s.icon} />
      </span>
      <span className={s.title}>{t(title)}</span>
    </Link>
  )
}
