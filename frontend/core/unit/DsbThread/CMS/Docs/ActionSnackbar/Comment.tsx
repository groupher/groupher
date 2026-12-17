import * as Icon from '@groupher/icons/site'
import type { FC } from 'react'

import useTrans from '~/hooks/useTrans'

import { DOC_ACTION_LABEL_KEY } from './constant'
import useSalon from './salon/comment'

const Comment: FC = () => {
  const s = useSalon()
  const { t } = useTrans()
  const label = t(DOC_ACTION_LABEL_KEY.COMMENT)

  return (
    <button type='button' className={s.button} aria-label={label} title={label}>
      <Icon.ChatCircleText className={s.icon} />
    </button>
  )
}

export default Comment
