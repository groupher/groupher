import type {
  Annotation,
  NormalizedRect,
  RegionGeometry,
  RegionAnchor,
  ViewportRect,
} from './types'

/** 将 DOMRect 转为可存入草稿的 CSS 像素矩形。 */
export function rectOf(rect: DOMRect): ViewportRect {
  return { left: rect.left, top: rect.top, width: rect.width, height: rect.height }
}

/** 向四边扩张裁切范围，为截图保留周围内容。 */
export function expandRect(rect: ViewportRect, pad: number): ViewportRect {
  return {
    left: rect.left - pad,
    top: rect.top - pad,
    width: rect.width + pad * 2,
    height: rect.height + pad * 2,
  }
}

/** 将矩形裁切在给定视口边界内。 */
export function clampRect(
  rect: ViewportRect,
  viewport: { width: number; height: number },
): ViewportRect {
  const left = Math.max(0, Math.min(rect.left, viewport.width))
  const top = Math.max(0, Math.min(rect.top, viewport.height))
  const right = Math.max(left, Math.min(rect.left + rect.width, viewport.width))
  const bottom = Math.max(top, Math.min(rect.top + rect.height, viewport.height))
  return { left, top, width: right - left, height: bottom - top }
}

/** 将视口坐标换算为相对容器的比例。 */
export function normalizeRect(rect: ViewportRect, container: ViewportRect): NormalizedRect {
  if (container.width <= 0 || container.height <= 0) {
    return { x: 0, y: 0, width: 0, height: 0 }
  }
  return {
    x: (rect.left - container.left) / container.width,
    y: (rect.top - container.top) / container.height,
    width: rect.width / container.width,
    height: rect.height / container.height,
  }
}

/** 依据当前容器恢复归一化矩形的视口坐标。 */
export function denormalizeRect(rect: NormalizedRect, container: ViewportRect): ViewportRect {
  return {
    left: container.left + rect.x * container.width,
    top: container.top + rect.y * container.height,
    width: rect.width * container.width,
    height: rect.height * container.height,
  }
}

/** 判断布局测量值的变化是否超过绝对或相对容差。 */
export function toleranceBreached(
  base: number | undefined,
  current: number,
  floor = 8,
  ratio = 0.2,
): boolean {
  if (base === undefined || !Number.isFinite(base) || !Number.isFinite(current)) return true
  const allowed = Math.max(floor, Math.abs(base) * ratio)
  return Math.abs(current - base) > allowed
}

/** 返回唯一匹配且有布局尺寸的锚点边界。 */
export function anchorRect(selector: string, root: Element = document.body): ViewportRect | null {
  if (!selector) return null
  const matches = root.matches(selector) ? [root] : root.querySelectorAll(selector)
  const element = matches.length === 1 ? matches[0] : null
  if (!element) return null
  const rect = element.getBoundingClientRect()
  if (rect.width === 0 && rect.height === 0) return null
  return rectOf(rect)
}

/** 计算水平或竖直相邻锚点的边缘距离。 */
export function currentGap(anchors: RegionGeometry['anchors']): number | undefined {
  if (anchors.left && anchors.right) {
    return anchors.right.rect.left - anchors.left.rect.left - anchors.left.rect.width
  }
  if (anchors.top && anchors.bottom) {
    return anchors.bottom.rect.top - anchors.top.rect.top - anchors.top.rect.height
  }
  return undefined
}

/**
 * Recomputes the live inner rectangle from the anchors captured at selection
 * time. Returns null as soon as the host layout moved past the tolerance.
 */
export function liveRegionRect(
  geometry: RegionGeometry,
  root: Element = document.body,
): ViewportRect | null {
  const anchors = geometry.anchors
  const live: RegionGeometry['anchors'] = {}

  for (const [key, anchor] of Object.entries(anchors) as [
    keyof RegionGeometry['anchors'],
    RegionAnchor | undefined,
  ][]) {
    if (key === 'gap' || key === 'baseWidth' || key === 'baseHeight' || !anchor) continue
    const rect = anchorRect(anchor.selector, root)
    if (!rect) return null
    live[key] = { selector: anchor.selector, rect }
  }

  if (anchors.gap !== undefined) {
    const gap = currentGap(live)
    if (gap === undefined || toleranceBreached(anchors.gap, gap)) return null
  }

  if (anchors.baseWidth !== undefined) {
    if (!live.left || !live.right) return null
    const width = live.right.rect.left - live.left.rect.left
    if (toleranceBreached(anchors.baseWidth, width)) return null
  }

  if (anchors.baseHeight !== undefined) {
    if (!live.top || !live.bottom) return null
    const height = live.bottom.rect.top - live.top.rect.top
    if (toleranceBreached(anchors.baseHeight, height)) return null
  }

  const bounds = anchorRect(geometry.containerSelector, root)
  return bounds ? denormalizeRect(geometry.inner, bounds) : null
}

/** 根据拖动起点与终点构造方向无关的选区。 */
export function selectionRect(
  start: { x: number; y: number },
  end: { x: number; y: number },
): ViewportRect {
  return {
    left: Math.min(start.x, end.x),
    top: Math.min(start.y, end.y),
    width: Math.abs(end.x - start.x),
    height: Math.abs(end.y - start.y),
  }
}

/** 判断选区是否存在低于最小值的边长。 */
export function isSmallRect(rect: ViewportRect, min = 3): boolean {
  return rect.width < min || rect.height < min
}

/** 取得该条标注用于局部截图的视口边界。 */
export function annotationRect(annotation: Annotation): ViewportRect {
  if (annotation.kind === 'region' && annotation.region) {
    return annotation.region.outerViewport
  }
  if (annotation.kind === 'text' && annotation.text?.rects.length) {
    const rects = annotation.text.rects
    const left = Math.min(...rects.map((rect) => rect.left))
    const top = Math.min(...rects.map((rect) => rect.top))
    const right = Math.max(...rects.map((rect) => rect.left + rect.width))
    const bottom = Math.max(...rects.map((rect) => rect.top + rect.height))
    return { left, top, width: right - left, height: bottom - top }
  }
  return annotation.viewport
}

/** 计算包围全部给定矩形的最小外框。 */
export function combinedRects(rects: ViewportRect[]): ViewportRect | null {
  if (!rects.length) return null
  const left = Math.min(...rects.map((rect) => rect.left))
  const top = Math.min(...rects.map((rect) => rect.top))
  const right = Math.max(...rects.map((rect) => rect.left + rect.width))
  const bottom = Math.max(...rects.map((rect) => rect.top + rect.height))
  return { left, top, width: right - left, height: bottom - top }
}
