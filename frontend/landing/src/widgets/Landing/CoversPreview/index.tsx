import { AnimatePresence, m, useReducedMotion } from 'motion/react'
import { useEffect } from 'react'

import { useCoverMotionActivation, useCoverMotionTarget } from '../../../stores/coverMotion/context'
import { useCoverScene } from '../../../stores/coverScene/context'
import useSalon from '../salon/covers_preview'
import MainCover from './MainCover'

import './styles.css'

export default function CoversPreview() {
  const s = useSalon()
  const { scene: activeScene } = useCoverScene()
  const registerCover = useCoverMotionTarget()
  const activateCover = useCoverMotionActivation()
  const reducedMotion = useReducedMotion() ?? false

  useEffect(() => {
    activateCover()
  }, [activateCover])

  return (
    <section className={s.wrapper} data-landing-section='cover'>
      <m.div ref={registerCover} className={s.gallery}>
        <AnimatePresence mode='wait' initial={false}>
          <MainCover key={activeScene.id} scene={activeScene} reducedMotion={reducedMotion} />
        </AnimatePresence>
      </m.div>
    </section>
  )
}
