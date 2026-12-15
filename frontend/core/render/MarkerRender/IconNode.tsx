'use client'

import { getDevLogoSrc, getIconFilePath, type TIconName } from '@groupher/icons/iconhub'
import { activeProvider } from '@groupher/icons/site-provider'
import FileText from '@groupher/icons/site/FileText'
import type { FC } from 'react'

import type { TMarkerIconValue } from '~/spec'
import IconHub from '~/ui/IconHub'

type TProps = {
  value: TMarkerIconValue
  size: number
  iconColorClass: string
  strokeIconClass: string
  color?: string
}

const IconNode: FC<TProps> = ({ value, size, iconColorClass, strokeIconClass, color }) => {
  const pixelSize = size * 4

  if (value.provider === 'dev') {
    return (
      <img
        src={getDevLogoSrc(value.src)}
        width={pixelSize}
        height={pixelSize}
        alt=''
        draggable={false}
        className='block object-contain'
      />
    )
  }

  if (
    activeProvider === 'phosphor' &&
    value.provider === 'phosphor' &&
    value.name === 'file-text' &&
    value.src === getIconFilePath('phosphor', 'file-text')
  ) {
    return (
      <FileText
        className={strokeIconClass}
        style={{ color, width: pixelSize, height: pixelSize }}
      />
    )
  }

  return (
    <IconHub
      provider={value.provider}
      icon={value.name as TIconName}
      mode='mask'
      size={size}
      className={iconColorClass}
      style={color ? { backgroundColor: color } : undefined}
    />
  )
}

export default IconNode
