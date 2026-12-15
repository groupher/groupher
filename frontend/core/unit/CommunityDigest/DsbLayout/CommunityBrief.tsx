import ChangelogSVG from '@groupher/icons/artwork/TadaRaw'
import GithubSVG from '@groupher/icons/logos/GitHubCompact'
import ArrowSVG from '@groupher/icons/site/ArrowUpRight'
import OptionArrowSVG from '@groupher/icons/site/CaretUpDown'
import DiscussSVG from '@groupher/icons/site/Discussion'
import GlobalSVG from '@groupher/icons/site/Globe'
import AboutSVG from '@groupher/icons/site/Info'
import KanbanSVG from '@groupher/icons/site/Kanban'
import PlusSVG from '@groupher/icons/site/PlusCircle'
import SettingSVG from '@groupher/icons/site/Settings'
import GuideSVG from '@groupher/icons/site/Signpost'

import { BRAND_LAYOUT } from '~/const/layout'
import { APPLY } from '~/const/route'
import { THREAD_PATH } from '~/const/thread'
import { assetSrc } from '~/helper'
import useLayout from '~/hooks/useLayout'
import usePublicThreads from '~/hooks/usePublicThreads'
import useTrans from '~/hooks/useTrans'
import Img from '~/Img'
import { Link } from '~/platform'
import useCommunity from '~/stores/community/hooks'
import useDsb from '~/stores/dsb/hooks'
import ImgFallback from '~/ui/ImgFallback'
import Tooltip from '~/ui/Tooltip'

import useSalon, { cn } from '../salon/dashboard_layout/community_brief'

export default function CommunityBrief() {
  const s = useSalon()

  const threads = usePublicThreads()
  const { title, logo, slug } = useCommunity()
  const dsb$ = useDsb()
  const homepage = dsb$.homepage?.trim()
  const { brandLayout } = useLayout()
  const { t } = useTrans()

  return (
    <div className={s.wrapper}>
      <Tooltip
        content={
          <div className={s.topPanel}>
            {homepage && (
              <Link navigation='document' className={cn(s.panelItem, s.outside)} href={homepage}>
                <GlobalSVG className={s.icon} />
                <div>{t('dsb.community_brief.back_home')}</div>
                <div className='grow' />
                <ArrowSVG className={s.arrowIcon} />
              </Link>
            )}

            <Link navigation='document' className={cn(s.panelItem, s.outside)} href={`/${slug}`}>
              <GithubSVG className={s.icon} />
              <div>{t('dsb.community_brief.github')}</div>
              <div className='grow' />
              <ArrowSVG className={s.arrowIcon} />
            </Link>

            <div className={s.divider} />
            <Link navigation='document' className={cn(s.panelItem, s.outside)} href={APPLY}>
              <PlusSVG className={s.icon} />
              <div>{t('dsb.community_brief.new_community')}</div>
              <div className='grow' />
              <ArrowSVG className={s.arrowIcon} />
            </Link>
          </div>
        }
        placement='bottom'
        hideOnClick={false}
        offset={[0, -36]}
        trigger='click'
        noPadding
      >
        <div className={s.menuWrapper}>
          {brandLayout !== BRAND_LAYOUT.TEXT && (
            <Img
              className={s.logo}
              src={assetSrc(logo ?? '')}
              fallback={<ImgFallback title={title} />}
            />
          )}
          {brandLayout !== BRAND_LAYOUT.LOGO && <div className={s.title}>{title}</div>}

          <div className={s.levelLabel}>{t('dsb.community_brief.plan_free')}</div>

          <div className='mr-3' />
          <OptionArrowSVG className={s.optArrowIcon} />
        </div>
      </Tooltip>

      <div className={s.slash}>/</div>

      <Tooltip
        content={
          <div className={s.topPanel}>
            {threads.map((item) => {
              return (
                <Link
                  key={item.slug}
                  navigation='document'
                  className={s.panelItem}
                  href={`/${slug}/${item.slug}`}
                >
                  {item.slug === THREAD_PATH.POST && <DiscussSVG className={s.icon} />}
                  {item.slug === THREAD_PATH.KANBAN && <KanbanSVG className={s.icon} />}
                  {item.slug === THREAD_PATH.CHANGELOG && <ChangelogSVG className={s.icon} />}
                  {item.slug === THREAD_PATH.DOC && <GuideSVG className={s.icon} />}

                  {item.slug !== THREAD_PATH.ABOUT && <div>{item.title}</div>}
                </Link>
              )
            })}

            <Link
              navigation='document'
              className={s.panelItem}
              href={`/${slug}/${THREAD_PATH.ABOUT}`}
            >
              <AboutSVG className={s.icon} />
              <div>{t('dsb.community_brief.about')}</div>
            </Link>
          </div>
        }
        placement='bottom'
        hideOnClick={false}
        offset={[0, -36]}
        trigger='click'
        noPadding
      >
        <div className={s.menuWrapper}>
          <SettingSVG className={cn(s.icon, 'mr-0')} />
          <div className={s.title}>{t('dsb.community_brief.dashboard')}</div>
          <div className='mr-3' />
          <OptionArrowSVG className={s.optArrowIcon} />
        </div>
      </Tooltip>
    </div>
  )
}
