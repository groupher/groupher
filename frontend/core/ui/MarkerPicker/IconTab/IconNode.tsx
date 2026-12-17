'use client'

import {
  getDevLogoFilePath,
  getDevLogoSrc,
  getIconSymbolId,
  type TIconName,
} from '@groupher/icons/iconhub'
import { type FC } from 'react'

import IconHub from '~/ui/IconHub'

import type { TDevLogoOption, TIconListOption } from '../spec'

type TProps = {
  item: TIconListOption
  iconClassName: string
  color?: string
  sprite?: string
}

const isDevLogoOption = (item: TIconListOption): item is TDevLogoOption => item.type === 'dev'

const IconNode: FC<TProps> = ({ item, iconClassName, color, sprite }) => {
  if (isDevLogoOption(item)) {
    return (
      <img
        src={getDevLogoSrc(getDevLogoFilePath(item.name))}
        alt=''
        draggable={false}
        className='block size-5 object-contain'
      />
    )
  }

  return (
    <IconHub
      provider={item.provider}
      icon={item.name as TIconName}
      mode='sprite'
      spriteHref={sprite && `/icons${sprite}#${getIconSymbolId(item.provider, item.name)}`}
      size={4.5}
      className={iconClassName}
      style={color ? { color } : undefined}
    />
  )
}

export default IconNode
