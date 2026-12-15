/*
 *
 * PublishButton
 *
 */

import * as Icon from '@groupher/icons/site'
import { type FC, memo } from 'react'

import useSalon from '../salon/publish_button/sidebar_header_layout'

type TProps = {
  text: string
}

const SidebarHeaderLayout: FC<TProps> = ({ text }) => {
  const s = useSalon()

  return (
    <div className={s.wrapper}>
      <Icon.Edit className={s.editIcon} />
      <div className={s.title}>{text}</div>
    </div>
  )
}

export default memo(SidebarHeaderLayout)
