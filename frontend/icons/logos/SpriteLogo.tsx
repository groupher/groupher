import type { SVGProps } from 'react'

import { LOGO_SPRITE_PATH } from './sprite-path'

export function spriteLogo(name: string, defaults: SVGProps<SVGSVGElement>) {
  return function SpriteLogo(props: SVGProps<SVGSVGElement>) {
    return (
      <svg xmlns='http://www.w3.org/2000/svg' {...defaults} {...props}>
        <use href={LOGO_SPRITE_PATH + '#' + name} />
      </svg>
    )
  }
}
