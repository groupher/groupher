/*
 *
 * ArticlePinLabel
 *
 */

import * as Icon from '@groupher/icons/site'
import type { FC } from 'react'

import { cn } from '~/css'

import useSalon from './salon'

type TProps = {
  className?: string
  isPinned?: boolean
}
const ArticlePinLabel: FC<TProps> = ({ isPinned, className }) => {
  const s = useSalon()

  if (isPinned) return <Icon.PushPin className={cn(s.pinIcon, className)} />

  return null
}

export default ArticlePinLabel
