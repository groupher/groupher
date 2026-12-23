import {
  AnimatePresence,
  LazyMotion,
  domAnimation,
  m,
  useReducedMotion,
  useTransform,
} from 'motion/react'
import { useEffect } from 'react'

import {
  useCoverMotionActivation,
  useCoverMotionTarget,
  usePickerCollapse,
} from '../../../stores/coverMotion/context'
import { useCoverScene } from '../../../stores/coverScene/context'
import useSalon from '../salon/covers_preview'
import MainCover from './MainCover'
import WallpaperPicker from './WallpaperPicker'

import './styles.css'

export default function CoversPreview() {
  const s = useSalon()
  const { scene: activeScene } = useCoverScene()
  const registerCover = useCoverMotionTarget()
  const activateCover = useCoverMotionActivation()
  const reducedMotion = useReducedMotion() ?? false

  const collapse = usePickerCollapse()
  const boxShadow = useTransform(collapse, (value) => {
    if (value <= 0 || value >= 1) return 'none'
    const alpha = Math.min(value / 0.45, 1, (1 - value) / 0.25) * 0.14
    return `0 15px 22px -13px rgba(34, 28, 52, ${alpha})`
  })

  useEffect(() => {
    activateCover()
  }, [activateCover])

  return (
    <LazyMotion features={domAnimation}>
      <section className={s.wrapper} data-landing-section='cover'>
        <m.div
          style={reducedMotion ? undefined : { boxShadow }}
          ref={registerCover}
          className={s.gallery}
        >
          <AnimatePresence mode='wait' initial={false}>
            <MainCover key={activeScene.id} scene={activeScene} reducedMotion={reducedMotion} />
          </AnimatePresence>
        </m.div>
        <WallpaperPicker />
      </section>
    </LazyMotion>
  )
}
