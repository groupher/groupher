import ChangelogSVG from '@groupher/icons/artwork/TadaRaw'
import * as Logo from '@groupher/icons/logos'
import * as Icon from '@groupher/icons/site'

import { BRAND_LAYOUT } from '~/const/layout'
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
import { workspaceApplyHref, workspaceCommunityHref } from './public-links'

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
                <Icon.Globe className={s.icon} />
                <div>{t('dsb.community_brief.back_home')}</div>
                <div className='grow' />
                <Icon.ArrowUpRight className={s.arrowIcon} />
              </Link>
            )}

            <Link
              navigation='document'
              className={cn(s.panelItem, s.outside)}
              href={workspaceCommunityHref(`/${slug}`)}
            >
              <Logo.GitHubCompact className={s.icon} />
              <div>{t('dsb.community_brief.github')}</div>
              <div className='grow' />
              <Icon.ArrowUpRight className={s.arrowIcon} />
            </Link>

            <div className={s.divider} />
            <Link
              navigation='document'
              className={cn(s.panelItem, s.outside)}
              href={workspaceApplyHref()}
            >
              <Icon.PlusCircle className={s.icon} />
              <div>{t('dsb.community_brief.new_community')}</div>
              <div className='grow' />
              <Icon.ArrowUpRight className={s.arrowIcon} />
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
          <Icon.CaretUpDown className={s.optArrowIcon} />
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
                  href={workspaceCommunityHref(`/${slug}/${item.slug}`)}
                >
                  {item.slug === THREAD_PATH.POST && <Icon.Discussion className={s.icon} />}
                  {item.slug === THREAD_PATH.KANBAN && <Icon.Kanban className={s.icon} />}
                  {item.slug === THREAD_PATH.CHANGELOG && <ChangelogSVG className={s.icon} />}
                  {item.slug === THREAD_PATH.DOC && <Icon.Signpost className={s.icon} />}

                  {item.slug !== THREAD_PATH.ABOUT && <div>{item.title}</div>}
                </Link>
              )
            })}

            <Link
              navigation='document'
              className={s.panelItem}
              href={workspaceCommunityHref(`/${slug}/${THREAD_PATH.ABOUT}`)}
            >
              <Icon.Info className={s.icon} />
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
          <Icon.Settings className={cn(s.icon, 'mr-0')} />
          <div className={s.title}>{t('dsb.community_brief.dashboard')}</div>
          <div className='mr-3' />
          <Icon.CaretUpDown className={s.optArrowIcon} />
        </div>
      </Tooltip>
    </div>
  )
}
