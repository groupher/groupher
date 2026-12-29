/*
 * ArticleViewer
 */

import { useEffect, useState } from 'react'

import ArticleBody from '~/render/ArtimentBody'
import type { TChangelog } from '~/spec'
import useCommunity from '~/stores/community/hooks'
import GotoTop from '~/ui/GotoTop'
import { ArticleContentLoading } from '~/ui/Loading'
import ViewportTracker from '~/ui/ViewportTracker'
import ReportAction from '~/unit/AlertWall/ReportAction'
import ReviewNotice from '~/unit/AlertWall/ReviewNotice'

import ArticleFooter from '../ArticleFooter'
import useLogic from '../useLogic'
import ArticleInfo from './ArticleInfo'
import FixedHeader from './FixedHeader'
import Header from './Header'
import useSalon, { cn } from './salon'

type TProps = {
  isFullView?: boolean
}

const INIT_VIEW_STATE = {
  fixedHeaderVisible: false,
  footerVisible: false,
  trackerReady: false,
}

export default function ChangelogViewer({ isFullView = true }: TProps) {
  const s = useSalon()

  const { loading, article, stats, viewerState } = useLogic()
  const { slug: community } = useCommunity()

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
          article={article as TChangelog}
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
      {article.thread === 'CHANGELOG' && article.innerId && (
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
