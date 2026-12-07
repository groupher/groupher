import type { Over } from '@dnd-kit/core'

/** 优先读取拖拽项的实时矩形，否则使用 DnD Kit 的缓存矩形。 */
export const getOverRect = (over: Over): DOMRect | typeof over.rect => {
  const getRect = over.data.current?.getRect
  const rect = typeof getRect === 'function' ? getRect() : null

  return rect || over.rect
}
