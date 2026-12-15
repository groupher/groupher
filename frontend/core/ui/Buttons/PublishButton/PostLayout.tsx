/*
 *
 * PublishButton
 *
 */

import EditPenSVG from '@groupher/icons/site/Edit'
import { type FC, memo } from 'react'

import useSalon from '../salon/publish_button/post_layout'

type TProps = {
  text: string
}

const PostLayout: FC<TProps> = ({ text }) => {
  const s = useSalon()

  return (
    <div className={s.wrapper}>
      <EditPenSVG className={s.editIcon} />
      <div className={s.title}>{text}</div>
      <div className='grow' />
    </div>
  )
}

export default memo(PostLayout)
