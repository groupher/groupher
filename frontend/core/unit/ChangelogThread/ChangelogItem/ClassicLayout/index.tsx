/*
 *
 * ChangelogItem
 *
 */

import ShareSVG from '@groupher/icons/site/Share'
import { type FC, memo } from 'react'

import { THREAD_PATH } from '~/const/thread'
import usePreviewItemActive from '~/hooks/usePreviewItemActive'
import type { TArticleState, TChangelog } from '~/spec'
import useCommunity from '~/stores/community/hooks'
import CommunityPreviewLink from '~/ui/CommunityPreviewLink'
import CoverImage from '~/ui/CoverImage'
import ReadableDate from '~/ui/ReadableDate'
import CommentsCount from '~/unit/CommentsCount'
import EmotionSelector from '~/unit/EmotionSelector'

import { demoEmotion, demoTags } from '../constant'
import SolidTagList from '../SolidTagList'
import Author from './Author'
import useSalon from './salon/article_layout'

type TProps = {
  viewModel: TArticleState<TChangelog>
}

const ClassicLayout: FC<TProps> = ({ viewModel }) => {
  const { content: article, stats } = viewModel
  const innerId = String(article.innerId ?? '')
  const isActive = usePreviewItemActive(innerId, THREAD_PATH.CHANGELOG)
  const s = useSalon({ active: isActive })
  const { slug } = useCommunity()

  return (
    <div className={s.wrapper}>
      <div className={s.main}>
        <CoverImage />
        <CommunityPreviewLink
          className={s.title}
          href={`/${slug}/${THREAD_PATH.CHANGELOG}/${innerId}`}
          previewId={innerId}
        >
          {article.title}
          <div className={s.version}>v3.21</div>
        </CommunityPreviewLink>
        <div className={s.tags}>
          <SolidTagList tags={demoTags} />
          <div className={s.dateTime}>
            <ReadableDate date={article.insertedAt ?? ''} withTime={false} />
          </div>
        </div>
        <div className={s.body}>
          这次俄乌冲突出现侮辱乌女性的评论就是1450干的，刷完评论就截图转发外网，成为外媒攻击中国人的“口实”。
          这种行为十分危险，战争期间各种武装组织骚动，随时对我国在乌克兰撤侨的6000人直接造成生命威胁。前段时间，刘学州那个找爸妈的孩子，也是被1450它们网暴死的。
          （1450罪恶滔天啊！1450是九世恶人下凡！连孩子都不放过。
        </div>
        {article.author && <Author user={article.author} />}
        <div className={s.footer}>
          <EmotionSelector emotions={demoEmotion} />
          <div className='grow' />
          <CommentsCount count={stats?.commentsCount ?? 0} size='medium' right={15} />
          <ShareSVG className={s.shareIcon} />
        </div>
      </div>
    </div>
  )
}

export default memo(ClassicLayout)
