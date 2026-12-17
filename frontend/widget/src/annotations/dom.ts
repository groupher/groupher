import { normalizationContainer } from './region-container'
import type { AnnotationText, RegionGeometry, ViewportRect } from './types'

/** 判断元素是否属于 Widget 的标注覆盖层。 */
export function isOverlayElement(element: Element | null): boolean {
  return Boolean(
    element?.closest(
      'groupher-widget-host, groupher-widget, groupher-widget-overlay, [data-groupher-annotation-overlay]',
    ),
  )
}

/** 从视口坐标定位宿主页元素。 */
export function elementAtPoint(x: number, y: number): Element | null {
  let element = document.elementFromPoint(x, y)
  while (element?.shadowRoot) {
    const inner = element.shadowRoot.elementFromPoint(x, y)
    if (!inner || inner === element) break
    element = inner
  }
  return element
}

/** 从事件中取得用于标注的 DOM 元素。 */
export function eventElement(event: Event): Element | null {
  const path = event.composedPath()
  for (const node of path) {
    if (node instanceof Element) return node
  }
  return event.target instanceof Element ? event.target : null
}

/** 为元素生成选择器的单段。 */
export function selectorSegment(element: Element): string {
  if (element.id) return `#${CSS.escape(element.id)}`
  const testId = element.getAttribute('data-testid')
  if (testId) return `[data-testid="${CSS.escape(testId)}"]`
  const objectKey = element.getAttribute('data-groupher-object-key')
  if (objectKey) return `[data-groupher-object-key="${CSS.escape(objectKey)}"]`
  return element.tagName.toLowerCase()
}

/** 生成可在宿主页重新定位元素的选择器。 */
export function stableSelector(element: Element, root: Element = document.body): string {
  const direct = selectorSegment(element)
  if (direct !== element.tagName.toLowerCase() && document.querySelectorAll(direct).length === 1) {
    return direct
  }

  const segments: string[] = []
  let current: Element | null = element
  while (current && current !== root && current !== document.documentElement) {
    segments.unshift(selectorSegment(current))
    current = current.parentElement
  }
  return segments.length ? segments.join(' > ') : direct
}

/** 生成相对于业务对象根元素的选择器。 */
export function relativeSelector(element: Element, container: Element): string {
  const segments: string[] = []
  let current: Element | null = element
  while (current && current !== container) {
    const parent: Element | null = current.parentElement
    if (!parent) break
    let segment = current.tagName.toLowerCase()
    const currentId = current.getAttribute('data-testid')
    if (currentId) segment = `[data-testid="${CSS.escape(currentId)}"]`
    else {
      const sameTag = Array.from(parent.children).filter(
        (child) => child.tagName === current!.tagName,
      )
      if (sameTag.length > 1) segment += `:nth-of-type(${sameTag.indexOf(current) + 1})`
    }
    segments.unshift(segment)
    current = parent
  }
  return segments.join(' > ')
}

/** 在给定根节点下安全解析选择器。 */
export function findRelative(root: ParentNode, selector: string): Element | null {
  if (!selector) return null
  try {
    return root.querySelector(selector)
  } catch {
    return null
  }
}

function findUnique(root: ParentNode, selector: string): Element | null {
  if (!selector) return null
  try {
    const matches = root.querySelectorAll(selector)
    return matches.length === 1 ? matches[0] : null
  } catch {
    return null
  }
}

/** 定位标注所属的唯一业务对象根元素。 */
export function objectRoot(annotation: {
  identity: { businessObjectKey?: string; scope?: string }
}): Element | null {
  const key = annotation.identity.businessObjectKey
  if (!key || annotation.identity.scope === 'page') return document.body
  return findUnique(document, `[data-groupher-object-key="${CSS.escape(key)}"]`)
}

/** 定位标注目标并校验其属性及状态。 */
export function findAnnotationElement(annotation: {
  identity: { businessObjectKey?: string; stateKey?: string; scope?: string; hostStateKey?: string }
  target: { selector: string; relativeSelector?: string; attributes?: Record<string, string> }
}): Element | null {
  const root = objectRoot(annotation)
  if (!root) return null
  const target = annotation.target
  const element =
    (root.matches(target.selector) ? root : findUnique(root, target.selector)) ??
    findUnique(root, target.relativeSelector ?? '')
  if (!element) return null
  const state = element
    .closest('[data-groupher-state-key]')
    ?.getAttribute('data-groupher-state-key')
  if (
    annotation.identity.stateKey &&
    annotation.identity.stateKey !== (state ?? annotation.identity.hostStateKey)
  )
    return null
  if (
    Object.entries(target.attributes ?? {}).some(
      ([key, value]) => element.getAttribute(key) !== value,
    )
  )
    return null
  return element
}

/** 从可访问名称或文本生成简短描述。 */
export function describeElement(element: Element): string {
  const text = (element.getAttribute('aria-label') || element.textContent || '')
    .replace(/\s+/g, ' ')
    .trim()
  if (text) return text.slice(0, 48)
  return element.tagName.toLowerCase()
}

/** 提取重新定位时用于校验的元素属性。 */
export function elementAttributes(element: Element): Record<string, string> {
  const result: Record<string, string> = {}
  for (const name of [
    'role',
    'aria-label',
    'name',
    'type',
    'data-testid',
    'data-groupher-object-key',
    'data-groupher-state-key',
  ]) {
    const value = element.getAttribute(name)
    if (value) result[name] = value
  }
  return result
}

/** 记录从根元素到节点的子节点索引路径。 */
export function nodePath(node: Node, root: Element): number[] {
  const path: number[] = []
  let current: Node | null = node
  while (current && current !== root) {
    const parent: Node | null = current.parentNode
    if (!parent) return []
    path.unshift(Array.prototype.indexOf.call(parent.childNodes, current))
    current = parent
  }
  return path
}

/** 从根元素按索引路径还原节点。 */
export function nodeAtPath(root: Element, path: number[]): Node | null {
  let current: Node | null = root
  for (const index of path) {
    current = current?.childNodes[index] ?? null
    if (!current) return null
  }
  return current
}

/** 计算文本边界在根节点文本中的偏移。 */
export function textOffset(root: Element, node: Node, offset: number): number {
  const range = document.createRange()
  range.setStart(root, 0)
  range.setEnd(node, offset)
  return range.toString().length
}

/** 将当前文本选区保存为可重定位的数据。 */
export function textSelection(): AnnotationText | null {
  const selection = window.getSelection()
  if (!selection || selection.rangeCount === 0 || selection.isCollapsed) return null
  const range = selection.getRangeAt(0)
  const quote = range.toString().replace(/\s+/g, ' ').trim()
  if (!quote) return null

  const startElement =
    range.startContainer.nodeType === Node.ELEMENT_NODE
      ? (range.startContainer as Element)
      : range.startContainer.parentElement
  const endElement =
    range.endContainer.nodeType === Node.ELEMENT_NODE
      ? (range.endContainer as Element)
      : range.endContainer.parentElement
  if (!startElement || !endElement) return null

  const container = startElement.closest('[data-groupher-object-key]') ?? document.body
  if (!container.contains(endElement)) return null
  if (isOverlayElement(startElement) || isOverlayElement(endElement)) return null

  const text = container.textContent ?? ''
  const start = textOffset(container, range.startContainer, range.startOffset)
  const end = textOffset(container, range.endContainer, range.endOffset)
  const rects = Array.from(range.getClientRects())
    .filter((rect) => rect.width > 0 && rect.height > 0)
    .map((rect) => ({ left: rect.left, top: rect.top, width: rect.width, height: rect.height }))

  return {
    quote,
    prefix: text.slice(Math.max(0, start - 30), start),
    suffix: text.slice(end, end + 30),
    startPath: nodePath(range.startContainer, container),
    endPath: nodePath(range.endContainer, container),
    startOffset: range.startOffset,
    endOffset: range.endOffset,
    rects,
  }
}

/** 从保存的文本锚点重新构造选区。 */
export function textSelectionRange(
  text: AnnotationText,
  root: ParentNode = document.body,
): Range | null {
  const container =
    root instanceof Element
      ? root
      : (document.querySelector('[data-groupher-object-key]') ?? document.body)
  const startNode = nodeAtPath(container as Element, text.startPath)
  const endNode = nodeAtPath(container as Element, text.endPath)
  if (!startNode || !endNode) return null

  try {
    const range = document.createRange()
    range.setStart(startNode, text.startOffset)
    range.setEnd(endNode, text.endOffset)
    if (range.toString().replace(/\s+/g, ' ').trim() !== text.quote) return null
    return range
  } catch {
    return null
  }
}

/** 读取恢复后文本选区的视口矩形。 */
export function textRects(
  text: AnnotationText,
  root: ParentNode = document.body,
): ViewportRect[] | null {
  const range = textSelectionRange(text, root)
  if (!range) return null
  return Array.from(range.getClientRects())
    .filter((rect) => rect.width > 0 && rect.height > 0)
    .map((rect) => ({ left: rect.left, top: rect.top, width: rect.width, height: rect.height }))
}

/** 为区域几何选取附近的布局锚点。 */
export function findRegionAnchors(
  selection: ViewportRect,
  container: Element,
): RegionGeometry['anchors'] {
  const candidates = Array.from(container.querySelectorAll('*')).filter((element) => {
    if (
      isOverlayElement(element) ||
      !element.matches('[id],[data-testid],[data-groupher-object-key],button,a,img,input')
    )
      return false
    if (findUnique(container, stableSelector(element)) !== element) return false
    const rect = element.getBoundingClientRect()
    return rect.width > 0 && rect.height > 0
  })

  let left: { element: Element; rect: ViewportRect } | undefined
  let right: { element: Element; rect: ViewportRect } | undefined
  let top: { element: Element; rect: ViewportRect } | undefined
  let bottom: { element: Element; rect: ViewportRect } | undefined

  for (const element of candidates) {
    const rect = element.getBoundingClientRect()
    if (
      rect.right > selection.left &&
      rect.left < selection.left + selection.width &&
      rect.bottom <= selection.top + 1 &&
      (!top || rect.bottom > top.rect.top + top.rect.height)
    ) {
      top = {
        element,
        rect: { left: rect.left, top: rect.top, width: rect.width, height: rect.height },
      }
    }
    if (
      rect.right > selection.left &&
      rect.left < selection.left + selection.width &&
      rect.top >= selection.top + selection.height - 1 &&
      (!bottom || rect.top < bottom.rect.top)
    ) {
      bottom = {
        element,
        rect: { left: rect.left, top: rect.top, width: rect.width, height: rect.height },
      }
    }
    if (
      rect.bottom > selection.top &&
      rect.top < selection.top + selection.height &&
      rect.right <= selection.left + 1 &&
      (!left || rect.right > left.rect.left + left.rect.width)
    ) {
      left = {
        element,
        rect: { left: rect.left, top: rect.top, width: rect.width, height: rect.height },
      }
    }
    if (
      rect.bottom > selection.top &&
      rect.top < selection.top + selection.height &&
      rect.left >= selection.left + selection.width - 1 &&
      (!right || rect.left < right.rect.left)
    ) {
      right = {
        element,
        rect: { left: rect.left, top: rect.top, width: rect.width, height: rect.height },
      }
    }
  }

  const gap = left && right ? right.rect.left - left.rect.left - left.rect.width : undefined
  const baseWidth = left && right ? right.rect.left - left.rect.left : undefined
  const baseHeight = top && bottom ? bottom.rect.top - top.rect.top : undefined

  return {
    ...(left ? { left: { selector: stableSelector(left.element), rect: left.rect } } : {}),
    ...(right ? { right: { selector: stableSelector(right.element), rect: right.rect } } : {}),
    ...(top ? { top: { selector: stableSelector(top.element), rect: top.rect } } : {}),
    ...(bottom ? { bottom: { selector: stableSelector(bottom.element), rect: bottom.rect } } : {}),
    ...(gap !== undefined ? { gap } : {}),
    ...(baseWidth !== undefined ? { baseWidth } : {}),
    ...(baseHeight !== undefined ? { baseHeight } : {}),
  }
}

/** 定位用于保存区域相对位置的容器。 */
export function regionContainer(element: Element): Element {
  return normalizationContainer(element)
}

/** 判断元素当前是否具有可显示的几何范围。 */
export function isVisible(element: Element): boolean {
  const rect = element.getBoundingClientRect()
  return rect.width > 0 && rect.height > 0 && getComputedStyle(element).visibility !== 'hidden'
}

const COLORS = ['#2f6fed', '#b45309', '#047857', '#7c3aed', '#be123c', '#0e7490']

/** 根据标注内容选择覆盖层颜色。 */
export function colorFor(id: string): string {
  let hash = 0
  for (let index = 0; index < id.length; index += 1) hash = (hash * 31 + id.charCodeAt(index)) >>> 0
  return COLORS[hash % COLORS.length]
}
