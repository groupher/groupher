import BackSVG from '@groupher/icons/site/Back'
import { type FC, memo } from 'react'

import type { TSpace } from '~/spec'

import useSalon from './salon/cancel_button'

type TProps = {
  text?: string
  onClick?: () => void
} & TSpace

const CancelButton: FC<TProps> = ({ text = '取消', onClick = console.log, ...spacing }) => {
  const s = useSalon({ ...spacing })

  return (
    <button type='button' className={s.wrapper} onClick={onClick}>
      <BackSVG className={s.backIcon} />
      <span className={s.text}>{text}</span>
    </button>
  )
}

export default memo(CancelButton)
