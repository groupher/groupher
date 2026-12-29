/*
 * ArticleViewer
 */

import { useQuery } from '@tanstack/react-query'
import { useEffect, useState } from 'react'

import { BROADCAST_ARTICLE_LAYOUT } from '~/const/layout'
import useBroadcast from '~/hooks/useBroadcast'
import { Q } from '~/query'
import { articlePathOf } from '~/query/articlePath'
import ArticleBody from '~/render/ArtimentBody'
import useCommunity from '~/stores/community/hooks'
import GotoTop from '~/ui/GotoTop'
import { ArticleContentLoading } from '~/ui/Loading'
import ViewportTracker from '~/ui/ViewportTracker'
import ReportAction from '~/unit/AlertWall/ReportAction'
import ReviewNotice from '~/unit/AlertWall/ReviewNotice'
import PostSubscription from '~/unit/CommunitySubscription/PostSubscription'
import PostTicketProgress from '~/unit/PostTicketProgress'

import ArticleBroadcast from '../ArticleBroadcast'
import ArticleFooter from '../ArticleFooter'
import useLogic from '../useLogic'
import ArticleInfo from './ArticleInfo'
import FixedHeader from './FixedHeader'
import Header from './Header'
import PageAnnotations from './PageAnnotations'
import useSalon, { cn } from './salon'

type TProps = {
  isFullView?: boolean
}

const INIT_VIEW_STATE = {
  fixedHeaderVisible: false,
  footerVisible: false,
  trackerReady: false,
}

export default function PostViewer({ isFullView = true }: TProps) {
  const s = useSalon()

  const { loading, article, stats, viewerState } = useLogic()
  const { slug: community } = useCommunity()
  const postInnerId = Number(article.innerId)
  const ticketProgressQuery = useQuery(
    Q.ticket.postProgress(
      community,
      Number.isSafeInteger(postInnerId) && postInnerId > 0 ? [postInnerId] : [],
    ),
  )
  const ticketProgress = ticketProgressQuery.data?.find((item) => item.postInnerId === postInnerId)
  const broadcastConfig = useBroadcast()

  const [viewState, setViewState] = useState(INIT_VIEW_STATE)

  useEffect(() => {
    setViewState(INIT_VIEW_STATE)

    const raf = window.requestAnimationFrame(() =>
      setViewState((prev) => ({ ...prev, trackerReady: true })),
    )
    return () => window.cancelAnimationFrame(raf)
  }, [article.innerId])

  const { fixedHeaderVisible, footerVisible, trackerReady } = viewState

  const hideFixedHeader = () => setViewState((prev) => ({ ...prev, fixedHeaderVisible: false }))
  const showFixedHeader = () => setViewState((prev) => ({ ...prev, fixedHeaderVisible: true }))

  const hideFooter = () => setViewState((prev) => ({ ...prev, footerVisible: false }))
  const showFooter = () => setViewState((prev) => ({ ...prev, footerVisible: true }))

  return (
    <>
      {isFullView && (
        <FixedHeader
          article={article}
          stats={stats}
          viewerState={viewerState}
          visible={fixedHeaderVisible}
          footerVisible={footerVisible}
        />
      )}
      <Header article={article} />
      <div className={s.title}>
        <div className={s.titleText}>{article.title}</div>
        <div className={s.subTitle}>{article.innerId}</div>
      </div>
      <ArticleInfo article={article} stats={stats} viewerState={viewerState} />
      {articlePathOf(article).thread === 'POST' && <PostSubscription innerId={postInnerId} />}
      <div className='mt-3'>
        <PostTicketProgress progress={ticketProgress} cat={article.cat} />
      </div>
      {article.thread && article.thread !== 'DOC' && article.innerId && (
        <>
          <ReviewNotice
            authorLogin={article.author?.login}
            target={{
              type: 'ARTICLE',
              article: { community, thread: article.thread, innerId: article.innerId },
            }}
          />
          {article.version && (
            <ReportAction
              target={{
                type: 'ARTICLE',
                article: { community, thread: article.thread, innerId: article.innerId },
                observedVersion: article.version,
              }}
            />
          )}
        </>
      )}
      {isFullView && (
        <ViewportTracker
          onEnter={() => {
            if (!trackerReady) return
            hideFixedHeader()
          }}
          onLeave={() => {
            if (!trackerReady) return
            showFixedHeader()
          }}
        />
      )}
      {loading && <ArticleContentLoading num={1} top={15} bottom={30} left={-25} />}
      {!loading && (
        <div className={s.bodyWrapper}>
          <ArticleBody document={article.body ?? {}} />
        </div>
      )}

      {!loading && community && postInnerId > 0 && (
        <PageAnnotations community={community} innerId={String(postInnerId)} />
      )}

      {isFullView && broadcastConfig.broadcastArticleEnable && (
        <ArticleBroadcast
          top={20}
          bottom={30}
          color={broadcastConfig.broadcastArticleBg}
          simple={broadcastConfig.broadcastArticleLayout === BROADCAST_ARTICLE_LAYOUT.SIMPLE}
        />
      )}
      {isFullView && <ArticleFooter />}
      {isFullView && (
        <ViewportTracker
          onEnter={() => {
            if (!trackerReady) return
            showFooter()
          }}
          onLeave={() => {
            if (!trackerReady) return
            hideFooter()
          }}
        />
      )}
      {isFullView && (
        <div className={cn(s.gotoTop, fixedHeaderVisible ? 'visible' : 'invisible')}>
          <GotoTop type='drawer' />
        </div>
      )}
    </>
  )
}
