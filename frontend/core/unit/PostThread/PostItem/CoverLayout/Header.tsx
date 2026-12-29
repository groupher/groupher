import type { FC } from 'react'

import { THREAD_PATH } from '~/const/thread'
import type { TArticleViewerState, TPost } from '~/spec'
import useCommunity from '~/stores/community/hooks'
import CommunityPreviewLink from '~/ui/CommunityPreviewLink'

import ArticleReadLabel from '../../ArticleReadLabel'
import WidgetSourceLabel from '../../WidgetSourceLabel'
import useSalon from '../salon/cover_layout/header'

type TProps = {
  article: TPost
  viewerState: TArticleViewerState
}

const Header: FC<TProps> = ({ article, viewerState }) => {
  const s = useSalon()
  const { title } = article
  const { slug } = useCommunity()

  return (
    <div className={s.wrapper}>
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
      </div>
    </div>
  )
}

export default Header
