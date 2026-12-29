import * as Icon from '@groupher/icons/site'
import { type FC, memo } from 'react'

import { cutRest } from '~/fmt'
import Img from '~/Img'
import type { TComment } from '~/spec'

import useSalon from './salon/reply_bar'

type TProps = {
  data: TComment
}

const CommentReplyBar: FC<TProps> = ({ data }) => {
  const s = useSalon()
  const author = data.author ?? {}

  return (
    <div className={s.wrapper}>
      <Icon.ArrowBendUpLeft className={s.replyIcon} />
      <Img src={author.avatar ?? data.publicAuthor?.avatar ?? ''} className={s.avatar} noLazy />
      {cutRest(author.nickname ?? data.publicAuthor?.nickname ?? '', 20)}:
      <div
        className={s.replyToBody}
        // oxlint-disable-next-line react/no-danger -- Reply snippets are rendered from sanitized backend HTML.
        dangerouslySetInnerHTML={{
          __html: data.body?.html ?? '',
        }}
      />
      <div className='grow' />
      <div className={s.replyToFloor}>#{data.floor}</div>
    </div>
  )
}

export default memo(CommentReplyBar)
