import { m, useReducedMotion, useTransform } from 'motion/react'
import { useLayoutEffect, useRef } from 'react'

import { COVER_SCENES } from '../../../const/coverScenes'
import { usePickerCollapse } from '../../../stores/coverMotion/context'
import { useCoverScene } from '../../../stores/coverScene/context'
import useSalon from '../salon/covers_preview/wallpaper_picker'
import StaticWallpaperTile from './StaticWallpaperTile'

export default function WallpaperPicker() {
  const s = useSalon()
  const { scene, selectScene } = useCoverScene()
  const rail = useRef<HTMLDivElement>(null)
  const initialized = useRef(false)
  const reducedMotion = useReducedMotion()
  const progress = usePickerCollapse()
  const y = useTransform(progress, [0, 1], [0, -88])
  const visibility = useTransform(progress, (value) => (value >= 1 ? 'hidden' : 'visible'))
  const index = COVER_SCENES.indexOf(scene)

  useLayoutEffect(() => {
    const list = rail.current
    const selected = list?.querySelector<HTMLButtonElement>('[aria-pressed="true"]')
    if (!list || !selected) return
    const offset = selected.getBoundingClientRect().left - list.getBoundingClientRect().left
    list.scrollBy({
      left: offset + (selected.offsetWidth - list.clientWidth) / 2,
      behavior: initialized.current && !reducedMotion ? 'smooth' : 'instant',
    })
    initialized.current = true
  }, [index, reducedMotion])

  const step = (direction: number) => {
    const count = COVER_SCENES.length
    selectScene(COVER_SCENES[(index + direction + count) % count].id)
  }

  return (
    <m.div
      style={{ y: reducedMotion ? 0 : y, visibility }}
      className={s.picker}
      role='group'
      aria-label='Wallpapers'
    >
      <button
        className={s.step}
        type='button'
        aria-label='Previous wallpaper'
        onClick={() => step(-1)}
      />
      <div className={s.options} ref={rail}>
        {COVER_SCENES.map((item) => (
          <StaticWallpaperTile key={item.id} scene={item} />
        ))}
      </div>
      <button
        className={s.step}
        type='button'
        aria-label='Next wallpaper'
        onClick={() => step(1)}
      />
    </m.div>
  )
}
