'use client'

import * as Icon from '@groupher/icons/site'

import useTrans from '~/hooks/useTrans'
import { dsbRoutes, Link } from '~/platform'
import type { TDsbCoversConfig } from '~/spec'
import useCommunity from '~/stores/community/hooks'
import { Portal } from '~/unit/DsbThread'
import { resolveMenuTarget } from '~/unit/DsbThread/SideMenu/navigation'
import useConfirmedWorkspaceLocation from '~/unit/DsbThread/SideMenu/useConfirmedWorkspaceLocation'
import useWorkspaceMenuAccess from '~/unit/DsbThread/SideMenu/useWorkspaceMenuAccess'

import useSalon, { cn } from './salon'

type Props = {
  config: TDsbCoversConfig
}

export default function DsbCovers({ config }: Props) {
  const s = useSalon()
  const { t } = useTrans()
  const { slug } = useCommunity()
  const { searchStr } = useConfirmedWorkspaceLocation()
  const search = new URLSearchParams(searchStr)
  const { canAccess } = useWorkspaceMenuAccess()
  const groups = config.items
    .map((group) => ({
      ...group,
      items: group.items.flatMap((item) => {
        const target = resolveMenuTarget(item.seg, canAccess)
        return target ? [{ ...item, seg: target }] : []
      }),
    }))
    .filter((group) => group.items.length > 0)

  return (
    <div className={s.wrapper}>
      <Portal title={config.title} desc={config.desc} withDivider />

      <div className={s.groups}>
        {groups.map((group) => (
          <section key={group.groupTitle} className={s.group}>
            <div className={s.groupHeader}>
              <h4 className={s.groupTitle}>{group.groupTitle}</h4>
            </div>

            <div className={s.content}>
              {group.items.map((it) => {
                const pinned = Boolean(it.pinned)

                return (
                  <Link
                    key={`${group.groupTitle}:${it.seg}`}
                    className={s.block}
                    route={dsbRoutes.section({
                      community: slug,
                      section: it.seg,
                      search: { lang: search.get('lang'), mode: search.get('mode') },
                    })}
                    navigation='router'
                  >
                    <button
                      type='button'
                      className={cn(s.pinBtn, pinned && s.pinBtnActive)}
                      aria-pressed={pinned}
                      aria-label={pinned ? t('dsb.covers.unpin') : t('dsb.covers.pin')}
                      onClick={(e) => {
                        e.preventDefault()
                        e.stopPropagation()
                        config.onTogglePin?.(it.seg, !pinned)
                      }}
                    >
                      <Icon.PushPin className={cn(s.pinIcon, pinned && s.pinIconActive)} />
                    </button>

                    {it.Icon ? <it.Icon className={s.icon} /> : null}

                    <div className='mt-auto'>
                      <div className={s.title}>{it.title}</div>
                      <p className={s.desc}>{it.desc}</p>
                    </div>
                  </Link>
                )
              })}
            </div>
          </section>
        ))}
      </div>
    </div>
  )
}
