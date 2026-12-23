import { describe, expect, it } from 'vitest'

import { COVER_SCENES } from '../../../const/coverScenes'
import { getCoverGeometry, getCoverSlot, SIDE_COUNT } from './coverLoop'

describe('cover loop geometry', () => {
  it('gives every scene one stable slot around each active scene', () => {
    expect(COVER_SCENES).toHaveLength(SIDE_COUNT * 2 + 1)

    for (const activeIndex of COVER_SCENES.keys()) {
      const slots = COVER_SCENES.map((_, index) => getCoverSlot(index, activeIndex))
      expect(slots.sort((left, right) => left - right)).toEqual(
        Array.from({ length: COVER_SCENES.length }, (_, index) => index - SIDE_COUNT),
      )
    }
  })

  it('wraps scenes across the edge and keeps the visible side tiles square', () => {
    const activeIndex = COVER_SCENES.findIndex((scene) => scene.id === 'feedback')
    const nextIndex = COVER_SCENES.findIndex((scene) => scene.id === 'creative')
    const shift = getCoverSlot(nextIndex, activeIndex)
    const firstSceneStart = getCoverSlot(0, activeIndex)

    expect(shift).toBe(2)
    expect(firstSceneStart - shift).toBe(-6)
    expect(getCoverSlot(0, nextIndex)).toBe(3)

    for (const side of [-1, 1]) {
      const tiles = Array.from({ length: SIDE_COUNT }, (_, i) =>
        getCoverGeometry(side * (i + 1), 1990),
      )
      expect(tiles.map((tile) => tile.width)).toEqual(Array(SIDE_COUNT).fill(48))
      expect(tiles.every((tile) => tile.height === tile.width)).toBe(true)
    }
    expect(getCoverGeometry(0, 1990).width).toBe(940)
  })
})
