import { type FC, lazy, Suspense } from 'react'

import { COMMUNITY_LAYOUT } from '~/const/layout'
import SIZE from '~/const/size'
import { THREAD_PATH } from '~/const/thread'
import useLayout from '~/hooks/useLayout'
import type { TArticleStats, TArticleViewerState, TPost } from '~/spec'
import useCommunity from '~/stores/community/hooks'
import CommunityPreviewLink from '~/ui/CommunityPreviewLink'
import LavaLampLoading from '~/ui/Loading/LavaLampLoading'
import TimeAgo from '~/ui/TimeAgo'
import Tooltip from '~/ui/Tooltip'
import CommentsCount from '~/unit/CommentsCount'
import TagsList from '~/unit/TagsList'

import ArticleReadLabel from '../../ArticleReadLabel'
import WidgetSourceLabel from '../../WidgetSourceLabel'
import useSalon from '../salon/quora_layout/header'

const UserCard = lazy(() => import('~/ui/Cards/UserCard'))

type TProps = {
  article: TPost
  stats: TArticleStats | null
  viewerState: TArticleViewerState
}

const Header: FC<TProps> = ({ article, stats, viewerState }) => {
  const { slug } = useCommunity()
  const { communityLayout } = useLayout()
  const { isPinned } = article

  const s = useSalon({ isPinned })

  const { author, title, innerId, communityTags, insertedAt } = article

  return (
    <section className={s.wrapper}>
      <div className={s.topping}>
        {article.publicAuthor?.type === 'anonymous' && (
          <div className={s.author}>{article.publicAuthor.nickname}</div>
        )}
        {author && (
          <Tooltip
            key={article.title}
            content={
              <Suspense fallback={<LavaLampLoading />}>
                <UserCard user={author} />
              </Suspense>
            }
            placement='bottom-start'
            offset={[-5, 0]}
            delay={500}
          >
            <div className={s.author}>{author.nickname}</div>
          </Tooltip>
        )}
        <div className={s.dot} />
        <div className='mr-0.5' />
        <div className={s.publish}>{insertedAt && <TimeAgo datetime={insertedAt} />}</div>
      </div>
      <div className={s.main}>
        <CommunityPreviewLink
          className={s.title}
          href={`/${slug}/${THREAD_PATH.POST}/${innerId}`}
          previewId={String(innerId ?? '')}
        >
          <ArticleReadLabel viewed={viewerState.viewerHasViewed} />
          {title}
        </CommunityPreviewLink>
        {article.source === 'widget' && (
          <WidgetSourceLabel
            site={article.widgetSite}
            community={slug}
            innerId={String(article.innerId ?? '')}
          />
        )}

        <TagsList items={communityTags ?? []} left={2} top='px' />
        <div className='grow' />
        {(stats?.commentsCount ?? 0) !== 0 && (
          <CommentsCount
            count={stats?.commentsCount ?? 0}
            size={SIZE.MEDIUM}
            right={communityLayout === COMMUNITY_LAYOUT.SIDEBAR ? 4 : 0}
          />
        )}
      </div>
    </section>
  )
}

export default Header
