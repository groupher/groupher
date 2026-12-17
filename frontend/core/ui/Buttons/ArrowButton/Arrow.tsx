import * as Icon from '@groupher/icons/site'
import type { FC } from 'react'

import type { TColorName } from '~/spec'

import useSalon from '../salon/arrow_button/arrow'

type TProps = {
  color: TColorName
  leftLayout: boolean
  reverseColor: boolean

  up: boolean
  down: boolean
}

const Arrow: FC<TProps> = ({ leftLayout, up, down }) => {
  const s = useSalon()

  if (!leftLayout) {
    if (down)
      return (
        <span className={s.downArrow}>
          <Icon.ArrowLeft className={s.downArrowIcon} />
        </span>
      )
    if (up)
      return (
        <span className={s.upArrow}>
          <Icon.ArrowLeft className={s.upArrowIcon} />
        </span>
      )

    return (
      <span className={s.rightArrow}>
        <Icon.ArrowLeft className={s.rightArrowIcon} />
      </span>
    )
  }

  return (
    <span className={s.leftArrow}>
      <Icon.ArrowLeft className={s.leftArrowIcon} />
    </span>
  )
}

export default Arrow
