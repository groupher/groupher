import { getIconFilePath, getIconSpriteHref, getIconSymbolId } from '@groupher/icons/iconhub'
import type { CSSProperties, FC } from 'react'

import type { TColorName, TSpace } from '~/spec'

import useSalon from './salon'
import type { TIcon, TProvider } from './spec'

type TMode = 'sprite' | 'mask'

type TProps = {
  testid?: string
  size?: number
  icon?: TIcon
  provider?: TProvider
  mode?: TMode
  sprite?: string
  color?: TColorName
  opacity?: number
  className?: string
  style?: CSSProperties
} & TSpace

const IconHub: FC<TProps> = ({
  testid: _testid = 'icon-hub',
  size = 3.5,
  icon = 'user',
  provider = 'fa',
  mode = 'mask',
  sprite,
  color,
  opacity,
  className,
  style: customStyle,
  ...spacing
}) => {
  const s = useSalon({ ...spacing, color, size, className, mode })
  const style = {
    opacity,
    ...customStyle,
    ...(mode === 'mask'
      ? {
          WebkitMaskImage: `url(${getIconFilePath(provider, icon)})`,
          maskImage: `url(${getIconFilePath(provider, icon)})`,
        }
      : {}),
  } as CSSProperties

  return (
    <div className={s.wrapper} data-testid={_testid}>
      {mode === 'sprite' ? (
        <svg aria-hidden='true' focusable='false' className={s.icon} style={style}>
          <use
            href={
              sprite
                ? `/icons${sprite}#${getIconSymbolId(provider, icon)}`
                : getIconSpriteHref(provider, icon)
            }
          />
        </svg>
      ) : (
        <span aria-hidden='true' className={s.icon} style={style} />
      )}
    </div>
  )
}

export default IconHub
