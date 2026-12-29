import { COVER_SCENES } from '../../../const/coverScenes'

export const SIDE_COUNT = Math.floor(COVER_SCENES.length / 2)
const COLUMNS = [
  { start: 1, count: 5, size: 48, offset: 54 },
  { start: 6, count: 4, size: 44, offset: 118 },
  { start: 10, count: 3, size: 38, offset: 177 },
  { start: 13, count: 2, size: 32, offset: 230 },
] as const

/** Maps a side slot to its compact wallpaper column. */
export const getCoverColumn = (slot: number) => {
  const n = Math.abs(slot)
  return n >= 13 ? 3 : n >= 10 ? 2 : n >= 6 ? 1 : 0
}
const COVER_HEIGHT = 640

export type TCoverSlot = {
  x: number
  y: number
  width: number
  height: number
}

export type TCoverTransition = { to: number; shift: number }

/** A scene keeps its identity while its position rotates around the active scene. */
export const getCoverSlot = (sceneIndex: number, activeIndex: number): number => {
  const forward = (sceneIndex - activeIndex + COVER_SCENES.length) % COVER_SCENES.length
  return forward > SIDE_COUNT ? forward - COVER_SCENES.length : forward
}

/** Fits the active cover and side tiles into the measured gallery width. */
export const getCoverGeometry = (slot: number, galleryWidth: number): TCoverSlot => {
  const coverWidth = Math.min(940, Math.max(0, galleryWidth - 504))
  if (!slot) return { x: -coverWidth / 2, y: 0, width: coverWidth, height: COVER_HEIGHT }

  const distance = Math.abs(slot)
  const { start, count, size, offset } = COLUMNS[getCoverColumn(slot)]
  // 循环切换时，越界的方块从最外列旁边淡入或淡出。
  const overflow = Math.max(0, distance - SIDE_COUNT)
  const row = (distance - start) % count
  const dx = Math.round(4 * Math.sin(slot * 4.1))
  const dy = Math.round(4 * Math.cos(slot * 2.3 + 1))
  return {
    x: Math.sign(slot) * (coverWidth / 2 + offset + (overflow ? 48 : 0)) - size / 2 + dx,
    y: (size - COVER_HEIGHT) / 2 + (row - (count - 1) / 2) * 66 + dy,
    width: size,
    height: size,
  }
}
