import * as Logo from '@groupher/icons/logos'
import { type FC, memo } from 'react'

import type { TSpace } from '~/spec'

import useSalon from './salon'

type TProps = {
  size: number
} & TSpace

const HomeLogo: FC<TProps> = ({ size, ...spacing }) => {
  const s = useSalon({ size, ...spacing })

  return <Logo.GroupherLite role='img' aria-label='Groupher' className={s.logo} />
}

export default memo(HomeLogo)
