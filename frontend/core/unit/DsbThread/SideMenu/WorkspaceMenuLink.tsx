import * as Icon from '@groupher/icons/site'

import useTrans from '~/hooks/useTrans'
import { dsbRoutes, Link, resolveDsbRoute } from '~/platform'
import type { TTransKey } from '~/spec'
import useCommunity from '~/stores/community/hooks'

import { activeMenuItem } from './navigation'
import useSalon from './salon/sub_menu_back'
import useConfirmedWorkspaceLocation from './useConfirmedWorkspaceLocation'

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
  const target = route ? resolveDsbRoute(route, {}) : href
  if (!target) return null
  return (
    <Link
      className={s.wrapper}
      navigation='router'
      href={target}
      aria-current={active ? 'page' : undefined}
    >
      {back ? (
        <Icon.CaretLeft className={s.backIcon} />
      ) : section === 'overview' ? (
        <Icon.ChartBar className={s.backIcon} />
      ) : (
        <Icon.GearFine className={s.backIcon} />
      )}
      <span className={s.title}>{t(title)}</span>
    </Link>
  )
}
