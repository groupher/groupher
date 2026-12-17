/*
 *
 * PublishButton
 *
 */

import * as Icon from '@groupher/icons/site'
import { type FC, memo } from 'react'

import useSalon from '../salon/publish_button/post_layout'

type TProps = {
  text: string
}

const PostLayout: FC<TProps> = ({ text }) => {
  const s = useSalon()

  return (
    <div className={s.wrapper}>
      <Icon.Edit className={s.editIcon} />
      <div className={s.title}>{text}</div>
      <div className='grow' />
    </div>
  )
}

export default memo(PostLayout)
