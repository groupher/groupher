import DemoSVG from '@groupher/icons/landing/DemoTV'
import { lazy, Suspense, useEffect, useRef, useState } from 'react'

import { ROUTE } from '~/const/route'
import { Link } from '~/platform'
import Button from '~/ui/Buttons/Button'
import ThemeSwitch from '~/ui/ThemeSwitch'

import IntroLinks from './IntroLinks'
import useSalon, { cn } from './salon'

const HOVER_DELAY = 150
const Panel = lazy(() => import('./Panel'))

export default function HomeHeader({ isHome = false }: { isHome?: boolean }) {
  const [activeMenu, setActiveMenu] = useState('')
  const [hasOpenedMenu, setHasOpenedMenu] = useState(false)
  const timerRef = useRef<number | null>(null)
  const isInsideRef = useRef(false)
  const headerRef = useRef<HTMLElement>(null)
  const [isSticky, setIsSticky] = useState(false)

  useEffect(() => {
    return () => {
      if (timerRef.current) window.clearTimeout(timerRef.current)
    }
  }, [])

  useEffect(() => {
    const update = () => setIsSticky(window.scrollY > 400)
    update()
    window.addEventListener('scroll', update, { passive: true })
    return () => window.removeEventListener('scroll', update)
  }, [])

  const cancelClose = () => {
    if (timerRef.current) {
      window.clearTimeout(timerRef.current)
      timerRef.current = null
    }
  }

  const scheduleClose = () => {
    if (timerRef.current) clearTimeout(timerRef.current)
    timerRef.current = window.setTimeout(() => {
      if (!isInsideRef.current) setActiveMenu('')
    }, HOVER_DELAY)
  }

  const handleMouseEnter = () => {
    isInsideRef.current = true
    cancelClose()
  }

  const handleMouseLeave = () => {
    isInsideRef.current = false
    scheduleClose()
  }

  const selectMenu = (menu: string) => {
    if (menu) setHasOpenedMenu(true)
    setActiveMenu(menu)
  }

  const s = useSalon({ isHome, extend: !!activeMenu, isSticky })

  return (
    <header ref={headerRef} className={s.header}>
      <div
        className={s.inner}
        onMouseEnter={handleMouseEnter}
        onMouseLeave={handleMouseLeave}
        aria-hidden='true'
      >
        <IntroLinks
          isHome={isHome}
          activeMenu={activeMenu}
          setActiveMenu={selectMenu}
          onLinkHover={cancelClose}
        />

        {hasOpenedMenu && (
          <Suspense fallback={null}>
            <Panel
              active={activeMenu}
              onMouseEnter={handleMouseEnter}
              onMouseLeave={handleMouseLeave}
            />
          </Suspense>
        )}

        <div className={s.extraInfo}>
          <ThemeSwitch />
          <div className={s.divider} />
          {!isSticky ? (
            <Link className={s.requestDemoLink} href={`/${ROUTE.BOOK_DEMO}`} navigation='router'>
              <DemoSVG className={s.demoIcon} />
              <div>预约演示</div>
            </Link>
          ) : (
            <Link
              className={cn(s.requestDemoLink, 'scale-90')}
              href={ROUTE.APPLY}
              navigation='document'
            >
              <Button space={3} className='bold-sm'>
                <span className='relative mr-2.5 flex size-3 scale-75 brightness-125'>
                  <span className='s-full bg-rainbow-purpleLite absolute inline-flex animate-ping rounded-full opacity-80'></span>
                  <span className='bg-rainbow-purple relative inline-flex size-3 rounded-full'></span>
                </span>
                开始使用
              </Button>
            </Link>
          )}
        </div>
      </div>
    </header>
  )
}
