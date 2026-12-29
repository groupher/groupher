import type { FC } from 'react'

import SIZE from '~/const/size'
import { THREAD_PATH } from '~/const/thread'
import type { TArticleStats, TArticleViewerState, TPost } from '~/spec'
import useCommunity from '~/stores/community/hooks'
import CommunityPreviewLink from '~/ui/CommunityPreviewLink'
import CommentsCount from '~/unit/CommentsCount'
import TagsList from '~/unit/TagsList'

import ArticleReadLabel from '../../ArticleReadLabel'
import WidgetSourceLabel from '../../WidgetSourceLabel'
import useSalon from '../salon/minimal_layout/header'

type TProps = {
  article: TPost
  stats: TArticleStats | null
  viewerState: TArticleViewerState
}

const Header: FC<TProps> = ({ article, stats, viewerState }) => {
  const s = useSalon()
  const { title, communityTags } = article
  const { slug } = useCommunity()

  return (
    <article className={s.wrapper}>
      <div className={s.main}>
        <ArticleReadLabel viewed={viewerState.viewerHasViewed} />
        <CommunityPreviewLink
          className={s.title}
          href={`/${slug}/${THREAD_PATH.POST}/${article.innerId}`}
          previewId={String(article.innerId ?? '')}
        >
          {title}
        </CommunityPreviewLink>
        {article.source === 'widget' && (
          <WidgetSourceLabel
            site={article.widgetSite}
            community={slug}
            innerId={String(article.innerId ?? '')}
          />
        )}
        {/*  @ts-ignore */}
        <TagsList items={communityTags ?? []} left={1} />
        <div className='grow' />
        {(stats?.commentsCount ?? 0) !== 0 && (
          <CommentsCount count={stats?.commentsCount ?? 0} size={SIZE.MEDIUM} />
        )}
      </div>
    </article>
  )
}

export default Header
