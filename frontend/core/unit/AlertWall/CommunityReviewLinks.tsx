import useTrans from '~/hooks/useTrans'
import { dsbRoutes, Link } from '~/platform'
import useWorkspaceMenuAccess from '~/unit/DsbThread/SideMenu/useWorkspaceMenuAccess'

/** 仅展示当前社区已授权的审核操作入口。 */
export default function CommunityReviewLinks({ community }: { community: string }) {
  const { t } = useTrans()
  const { canAccess } = useWorkspaceMenuAccess()
  return (
    <nav className='flex gap-4 text-sm'>
      {canAccess('review-queue') && (
        <Link
          className='underline'
          route={dsbRoutes.section({ community, section: 'review-queue' })}
          navigation='router'
        >
          {t('cms_review.pending_title')}
        </Link>
      )}
      {canAccess('review-bot') && (
        <Link
          className='underline'
          route={dsbRoutes.section({ community, section: 'review-bot' })}
          navigation='router'
        >
          {t('review_bot.settings')}
        </Link>
      )}
    </nav>
  )
}
