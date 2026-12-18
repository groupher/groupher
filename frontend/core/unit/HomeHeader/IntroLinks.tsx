import * as Icon from '@groupher/icons/site'
import type { FC } from 'react'

import { ROUTE } from '~/const/route'
import { Link } from '~/platform'

import { HEAD_MENU } from './constant'
import LandingBrand from './LandingBrand'
import useSalon, { cn } from './salon'

type TProps = {
  isHome: boolean
  activeMenu: string
  setActiveMenu: (menu: string) => void
  onLinkHover?: () => void
}

const IntroLinks: FC<TProps> = ({ isHome, activeMenu, setActiveMenu, onLinkHover }) => {
  const s = useSalon({ isHome })

  const handleHover = (menu: string) => {
    if (onLinkHover) onLinkHover()
    setActiveMenu(menu)
  }

  return (
    <>
      {isHome ? (
        <LandingBrand />
      ) : (
        <Link href='/' navigation='router' className={s.brand} onMouseEnter={onLinkHover}>
          <LandingBrand />
        </Link>
      )}

      <div className={s.links}>
        <button
          type='button'
          className={cn(s.stackLink, activeMenu === HEAD_MENU.PRODUCT && s.linkActive)}
          onMouseEnter={() => handleHover(HEAD_MENU.PRODUCT)}
        >
          解决方案 <Icon.CaretLeft className={s.arrowIcon} />
        </button>

        <button
          type='button'
          className={cn(s.stackLink, activeMenu === HEAD_MENU.COMMUNITY && s.linkActive)}
          onMouseEnter={() => handleHover(HEAD_MENU.COMMUNITY)}
        >
          社区 <Icon.CaretLeft className={s.arrowIcon} />
        </button>

        <button
          type='button'
          className={cn(s.stackLink, activeMenu === HEAD_MENU.DOCS && s.linkActive)}
          onMouseEnter={() => handleHover(HEAD_MENU.DOCS)}
        >
          文档 <Icon.CaretLeft className={s.arrowIcon} />
        </button>

        <Link
          className={s.linkItem}
          href={`/${ROUTE.PRICE}`}
          navigation='router'
          onMouseEnter={() => handleHover('')}
        >
          价格
        </Link>

        <Link
          className={s.linkItem}
          href={`/${ROUTE.OSS}`}
          navigation='router'
          onMouseEnter={() => handleHover('')}
        >
          开源
        </Link>

        <button
          type='button'
          className={cn(s.stackLink, activeMenu === HEAD_MENU.ABOUT && s.linkActive)}
          onMouseEnter={() => handleHover(HEAD_MENU.ABOUT)}
        >
          关于 <Icon.CaretLeft className={s.arrowIcon} />
        </button>
      </div>
    </>
  )
}

export default IntroLinks
