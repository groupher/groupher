import ReplyCurveSVG from '@groupher/icons/site/ArrowBendUpLeft'
import CheckBoldSVG from '@groupher/icons/site/Check'
import ExpandSVG from '@groupher/icons/site/Expand'
import type { FC } from 'react'

import useTrans from '~/hooks/useTrans'
import Img from '~/Img'
import type { TComment } from '~/spec'
import ImgFallback from '~/ui/ImgFallback'
import TimeAgo from '~/ui/TimeAgo'

import useActions from '../../useLogic/useActions'
import useSalon, { cn } from '../salon/desktop_view/fold_layout'

type TProps = {
  data: TComment
  isReply?: boolean
}

const FoldLayout: FC<TProps> = ({ data, isReply = false }) => {
  const s = useSalon()

  const { expandComment } = useActions()
  const { t } = useTrans()

  const isSolution = data.isSolution
  const author = data.author ?? {}
  const repliesCount = data.repliesCount ?? 0

  return (
    <button type='button' className={s.wrapper} onClick={() => expandComment(data.innerId)}>
      {isReply && <ReplyCurveSVG className={s.replyCurve} />}
      <ExpandSVG className={s.expandIcon} />
      <Img
        className={s.avatar}
        src={author.avatar ?? ''}
        fallback={<ImgFallback user={author} />}
        noLazy
      />
      <div
        className={s.commentBody}
        // oxlint-disable-next-line react/no-danger -- Folded comment bodies use sanitized HTML from the backend renderer.
        dangerouslySetInnerHTML={{
          __html: data.body?.html ?? '',
        }}
      />

      {(repliesCount > 0 || data.hasReplyEntries) && (
        <span className={s.repliesHint}>
          {repliesCount > 0
            ? `[ ${repliesCount} ${t(repliesCount === 1 ? 'comment.replies.one' : 'comment.replies.count')} ]`
            : t('comment.replies.records')}
        </span>
      )}

      {isSolution && (
        <CheckBoldSVG
          className={cn(s.solutionIcon, data.meta?.isArticleAuthorUpvoted && 'mt-1.5')}
        />
      )}
      <div className={s.createDate}>
        {data.insertedAt && <TimeAgo datetime={data.insertedAt} />}
      </div>
    </button>
  )
}

export default FoldLayout
