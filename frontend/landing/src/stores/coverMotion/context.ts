import { type MotionValue, useTransform } from 'motion/react'
import { createContext, use } from 'react'

type TCoverMotionContext = {
  progress: MotionValue<number>
  registerCover: (element: HTMLDivElement | null) => void
  activateCover: () => void
}

export const CoverMotionContext = createContext<TCoverMotionContext | null>(null)

const useCoverMotion = (): TCoverMotionContext => {
  const context = use(CoverMotionContext)
  if (!context) throw new Error('Cover motion must be used within Main')
  return context
}

/** Shares the opening cover's scroll progress with its animated descendants. */
export const useCoverMotionProgress = (): MotionValue<number> => useCoverMotion().progress

/** Registers the cover element used as the scroll animation target. */
export const useCoverMotionTarget = () => useCoverMotion().registerCover

/** Starts the cover animation after its scene is ready. */
export const useCoverMotionActivation = () => useCoverMotion().activateCover

/** Shares picker collapse progress with the feature tabs. */
export const usePickerCollapse = () => useTransform(useCoverMotionProgress(), [0, 0.3], [0, 1])
