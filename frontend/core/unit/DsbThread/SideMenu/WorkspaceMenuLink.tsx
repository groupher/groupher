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
  inbox: Icon.Envelope,
  mentions: Icon.BellSimple,
  'my-work': Icon.ListChecks,
  discussions: Icon.ChatsCircle,
  customers: Icon.Users,
  'feedback-insights': Icon.ChartLineUp,
  'ai-agent': Icon.Robot,
  automation: Icon.Repeat,
} as const

type TProps = { title: TTransKey; section?: string; href?: string; back?: boolean }

export default function WorkspaceMenuLink({ title, section, href, back }: TProps) {
  const { t } = useTrans()
  const { slug } = useCommunity()
  const { pathname, searchStr } = useConfirmedWorkspaceLocation()
  const search = new URLSearchParams(searchStr)
  const active = !!section && activeMenuItem(pathname, section)
  const s = useSalon(active)
  const route = section
    ? dsbRoutes.section({
        community: slug,
        section,
        search: {
          lang: search.get('lang'),
          mode: search.get('mode'),
        },
      })
    : undefined
  const MenuIcon = section
    ? (SECTION_ICON[section as keyof typeof SECTION_ICON] ?? Icon.GearFine)
    : Icon.GearFine
  const target = route ? resolveDsbRoute(route, {}) : href
  if (!target) return null
  return (
    <Link
      className={s.wrapper}
      navigation='router'
      href={target}
      aria-current={active ? 'page' : undefined}
    >
      <span className={s.iconBox}>
        {back ? <Icon.CaretLeft className={s.icon} /> : <MenuIcon className={s.icon} />}
      </span>
      <span className={s.title}>{t(title)}</span>
    </Link>
  )
}
