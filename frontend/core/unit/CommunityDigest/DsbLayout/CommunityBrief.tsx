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
import { dsbRoutes, Link } from '~/platform'
import useCommunity from '~/stores/community/hooks'
import useDsb from '~/stores/dsb/hooks'
import ImgFallback from '~/ui/ImgFallback'
import Tooltip from '~/ui/Tooltip'
import useWorkspaceMenuAccess from '~/unit/DsbThread/SideMenu/useWorkspaceMenuAccess'

import useSalon, { cn } from '../salon/dashboard_layout/community_brief'
import { workspaceApplyHref, workspaceCommunityHref } from './public-links'

export default function CommunityBrief({ compactImport = false }: { compactImport?: boolean }) {
  const s = useSalon(compactImport)

  const threads = usePublicThreads()
  const { title, logo, slug } = useCommunity()
  const dsb$ = useDsb()
  const homepage = dsb$.homepage?.trim()
  const { brandLayout } = useLayout()
  const { t } = useTrans()
  const { canAccess } = useWorkspaceMenuAccess()

  return (
    <div className={s.wrapper}>
      <Tooltip
        content={
          <div className={s.topPanel}>
            {canAccess('communities') && (
              <Link
                navigation='router'
                route={dsbRoutes.section({ community: slug, section: 'communities' })}
                preserveSearch
                className={s.panelItem}
              >
                <Icon.Users className={s.icon} />
                <div>{t('dsb.workspace.all_communities')}</div>
              </Link>
            )}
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
        accessibleContent
        placement='bottom'
        hideOnClick={false}
        offset={[0, -36]}
        trigger='click'
        noPadding
      >
        <button type='button' className={s.menuWrapper}>
          {brandLayout !== BRAND_LAYOUT.TEXT && (
            <Img
              className={s.logo}
              src={assetSrc(logo ?? '')}
              fallback={<ImgFallback title={title} />}
            />
          )}
          {brandLayout !== BRAND_LAYOUT.LOGO && <span className={s.title}>{title}</span>}

          <span className={s.levelLabel}>{t('dsb.community_brief.plan_free')}</span>

          <span className='mr-3' />
          <Icon.CaretUpDown className={s.optArrowIcon} />
        </button>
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
        accessibleContent
        placement='bottom'
        hideOnClick={false}
        offset={[0, -36]}
        trigger='click'
        noPadding
      >
        <button type='button' className={s.menuWrapper}>
          <Icon.Settings className={cn(s.icon, 'mr-0')} />
          <span className={s.title}>{t('dsb.community_brief.dashboard')}</span>
          <span className='mr-3' />
          <Icon.CaretUpDown className={s.optArrowIcon} />
        </button>
      </Tooltip>
    </div>
  )
}
