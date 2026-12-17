import * as Icon from '@groupher/icons/site'
import type { FC, SVGProps } from 'react'

import useSalon from './salon/action'

type TProps = {
  title: string
  desc: string
  Icon: FC<SVGProps<SVGSVGElement>>
  external?: boolean
}

const MenuItem: FC<TProps> = ({ title, desc, Icon: LocalIconGlyph, external = false }) => {
  const s = useSalon()

  return (
    <button type='button' className={s.menuItem}>
      <span className={s.menuIconBox}>
        <LocalIconGlyph className={s.menuIcon} />
      </span>
      <span className={s.menuText}>
        <span className={s.menuTitle}>
          {title}
          {external && <Icon.OpenExternal className={s.menuExternalIcon} />}
        </span>
        <span className={s.menuDesc}>{desc}</span>
      </span>
    </button>
  )
}

export default MenuItem
