/*
 *
 * NoticeBar
 *
 */

import * as Icon from '@groupher/icons/site'
import type { FC } from 'react'

import { Link } from '~/platform'
import type { TSpace } from '~/spec'
import TimeAgo from '~/ui/TimeAgo'

import { TYPE } from './constant'
import LocalIconGlyph from './Icon'
import useSalon, { cn } from './salon'
import type { TType } from './spec'

type TProps = {
  testid?: string
  type?: TType
  user?: {
    nickname: string
  } | null
  isArticleAuthor?: boolean
  content: string
  timestamp?: string | null
  explainLink?: string | null
  noBg?: boolean
} & TSpace

const NoticeBar: FC<TProps> = ({
  testid: _testid = 'notice-bar',
  type = TYPE.NOTICE,
  user = null,
  isArticleAuthor = false,
  content,
  timestamp = null,
  explainLink = null,
  noBg = false,
  ...spacing
}) => {
  const s = useSalon({ ...spacing })

  return (
    <div className={cn(s.wrapper, noBg && s.noBg)}>
      <LocalIconGlyph type={type} />
      <div className={s.main}>
        {user && <div className={s.userName}>{user.nickname}</div>}
        {isArticleAuthor && <div className={s.authorTag}>(作者)</div>}
        {content}
      </div>
      {timestamp && (
        <div className={s.timestamp}>
          <TimeAgo datetime={timestamp} />
        </div>
      )}
      {explainLink && (
        <Link href={explainLink} navigation='document' className={s.questionLink}>
          <Icon.Question className={s.questionIcon} />
        </Link>
      )}
    </div>
  )
}

export default NoticeBar
