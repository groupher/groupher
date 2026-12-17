'use client'

import { AnimatePresence, domAnimation, LazyMotion, m } from 'motion/react'
import { type FC, lazy, Suspense } from 'react'

import { HEAD_MENU } from './constant'
import useSalon from './salon/panel'

const CommunityIntros = lazy(() => import('./CommunityIntros'))
const DocsIntros = lazy(() => import('./DocsIntros'))
const FeatureIntros = lazy(() => import('./FeatureIntros'))

type TProps = {
  active: string | null
  onMouseEnter?: () => void
  onMouseLeave?: () => void
}

const Panel: FC<TProps> = ({ active, onMouseEnter, onMouseLeave }) => {
  const s = useSalon()

  return (
    <LazyMotion features={domAnimation}>
      <m.div
        initial={{ scaleY: 0, opacity: 0 }}
        className={s.wrapper}
        onMouseEnter={onMouseEnter}
        onMouseLeave={onMouseLeave}
        animate={{
          scaleY: active ? 1 : 0,
          opacity: active ? 1 : 0,
          pointerEvents: active ? 'auto' : 'none',
        }}
        transition={{
          type: 'spring',
          damping: 24,
          stiffness: 250,
          when: active ? 'beforeChildren' : 'afterChildren',
        }}
        style={{ transformOrigin: 'top' }}
      >
        <AnimatePresence mode='wait'>
          {active && (
            <m.div
              key={active}
              initial={{ opacity: 0, y: 16 }}
              animate={{ opacity: 1, y: 0 }}
              exit={{ opacity: 0, y: -16 }}
              transition={{ duration: 0.2, ease: 'easeOut' }}
            >
              <Suspense fallback={null}>
                {active === HEAD_MENU.PRODUCT && <FeatureIntros />}
                {active === HEAD_MENU.COMMUNITY && <CommunityIntros />}
                {active === HEAD_MENU.DOCS && <DocsIntros />}
              </Suspense>
            </m.div>
          )}
        </AnimatePresence>
      </m.div>
    </LazyMotion>
  )
}

export default Panel
