import { normalizationContainer } from './region-container'
import type { AnchorBoundary, AnnotationText, RegionGeometry, ViewportRect } from './types'

/** 判断命中元素是否属于 Widget 的标注工具层。 */
export function isOverlayElement(element: Element | null): boolean {
  return Boolean(
    element?.closest(
      'groupher-widget-host, groupher-widget, groupher-widget-overlay, [data-groupher-annotation-overlay]',
    ),
  )
}

/** 按视口坐标查找宿主命中元素。 */
export function elementAtPoint(x: number, y: number): Element | null {
  let element = document.elementFromPoint(x, y)
  while (element?.shadowRoot) {
    const inner = element.shadowRoot.elementFromPoint(x, y)
    if (!inner || inner === element) break
    element = inner
  }
  return element
}

/** 将命中位置转换为可访问 iframe 内的目标元素。 */
export function innerFrameTarget(element: Element, clientX: number, clientY: number): Element {
  while (element.localName === 'iframe') {
    const frame = element as HTMLIFrameElement
    const doc = frame.contentDocument
    if (!doc || !frame.offsetWidth || !frame.offsetHeight) break
    const bounds = frame.getBoundingClientRect()
    clientX = ((clientX - bounds.left) * frame.offsetWidth) / bounds.width - frame.clientLeft
    clientY = ((clientY - bounds.top) * frame.offsetHeight) / bounds.height - frame.clientTop
    const child = doc.elementFromPoint(clientX, clientY)
    if (!child) break
    element = child
  }
  return element
}

/** 将 frame 内元素的边界转换为顶层视口的 CSS 像素坐标。 */
export function viewportBounds(element: Element): DOMRect {
  let { left, top, width, height } = element.getBoundingClientRect()
  let frame = element.ownerDocument.defaultView?.frameElement as HTMLIFrameElement | null
  while (frame && element.ownerDocument !== document) {
    const bounds = frame.getBoundingClientRect()
    const scaleX = bounds.width / frame.offsetWidth
    const scaleY = bounds.height / frame.offsetHeight
    left = bounds.left + (left + frame.clientLeft) * scaleX
    top = bounds.top + (top + frame.clientTop) * scaleY
    width *= scaleX
    height *= scaleY
    element = frame
    frame = element.ownerDocument.defaultView?.frameElement as HTMLIFrameElement | null
  }
  return new DOMRect(left, top, width, height)
}

/** 记录恢复目标时要经过的 Shadow DOM 与 iframe 边界。 */
export function anchorBoundaries(element: Element): AnchorBoundary[] {
  const boundaries: AnchorBoundary[] = []
  for (;;) {
    const root = element.getRootNode()
    const host = (root as ShadowRoot).host
    if (host) {
      boundaries.unshift({ boundary: 'shadow', selector: stableSelector(host) })
      element = host
    } else {
      if (element.ownerDocument === document) break
      const frame = element.ownerDocument.defaultView?.frameElement
      if (!frame) break
      boundaries.unshift({
        boundary: 'frame',
        selector: stableSelector(frame),
        pathname: element.ownerDocument.location.pathname,
      })
      element = frame
    }
  }
  return boundaries
}

/** 从事件传播路径取出实际命中的元素。 */
export function eventElement(event: Event): Element | null {
  const path = event.composedPath()
  for (const node of path) {
    if (node instanceof Element) return node
  }
  return event.target instanceof Element ? event.target : null
}

/** 生成用于拼接元素路径的 CSS 选择器片段。 */
export function selectorSegment(element: Element): string {
  if (element.id) return `#${CSS.escape(element.id)}`
  const testId = element.getAttribute('data-testid')
  if (testId) return `[data-testid="${CSS.escape(testId)}"]`
  const objectKey = element.getAttribute('data-groupher-object-key')
  if (objectKey) return `[data-groupher-object-key="${CSS.escape(objectKey)}"]`
  return element.tagName.toLowerCase()
}

/** 为选取目标构造可在宿主 DOM 中重放的选择器。 */
export function stableSelector(
  element: Element,
  root: Element = element.ownerDocument.body,
): string {
  const direct = selectorSegment(element)
  if (
    direct !== element.tagName.toLowerCase() &&
    (element.getRootNode() as Document | ShadowRoot).querySelectorAll(direct).length === 1
  ) {
    return direct
  }

  const segments: string[] = []
  let current: Element | null = element
  while (current && current !== root && current !== element.ownerDocument.documentElement) {
    segments.unshift(selectorSegment(current))
    current = current.parentElement
  }
  return segments.length ? segments.join(' > ') : direct
}

/** 记录从业务容器到目标元素的局部路径。 */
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

/** 在已确认的根容器内解析相对选择器。 */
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

/** 根据标注的业务身份查找所属的宿主容器。 */
export function objectRoot(annotation: {
  identity: { businessObjectKey?: string; scope?: string }
}): Element | null {
  const key = annotation.identity.businessObjectKey
  if (!key || annotation.identity.scope === 'page') return document.body
  return findUnique(document, `[data-groupher-object-key="${CSS.escape(key)}"]`)
}

/** 根据边界链、业务容器和选择器重新定位标注。 */
export function findAnnotationElement(
  annotation: {
    identity: {
      businessObjectKey?: string
      stateKey?: string
      scope?: string
      hostStateKey?: string
    }
    target: {
      selector: string
      boundaries?: AnchorBoundary[]
      relativeSelector?: string
      attributes?: Record<string, string>
    }
  },
  onBoundary?: (root: Document | ShadowRoot) => void,
): Element | null {
  const root = objectRoot(annotation)
  if (!root) return null
  const target = annotation.target
  let scope: ParentNode = root
  for (const step of target.boundaries ?? []) {
    const host =
      scope === root && root.matches(step.selector) ? root : findUnique(scope, step.selector)
    if (!host) return null
    if (step.boundary === 'shadow' && host.shadowRoot) scope = host.shadowRoot
    else if (step.boundary === 'frame' && host.localName === 'iframe') {
      const doc = (host as HTMLIFrameElement).contentDocument
      if (!doc || doc.location.pathname !== step.pathname) return null
      scope = doc
    } else return null
    onBoundary?.(scope as Document | ShadowRoot)
  }
  const element =
    (scope === root && root.matches(target.selector) ? root : findUnique(scope, target.selector)) ??
    findUnique(scope, target.relativeSelector ?? '')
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

/** 为历史列表生成所选页面元素的可读名称。 */
export function describeElement(element: Element): string {
  const text = (element.getAttribute('aria-label') || element.textContent || '')
    .replace(/\s+/g, ' ')
    .trim()
  if (text) return text.slice(0, 48)
  return element.tagName.toLowerCase()
}

/** 提取标注描述允许记录的目标元素属性。 */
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

/** 以子节点索引记录文本节点相对容器的位置。 */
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

/** 从容器沿已记录的子节点索引找回文本节点。 */
export function nodeAtPath(root: Element, path: number[]): Node | null {
  let current: Node | null = root
  for (const index of path) {
    current = current?.childNodes[index] ?? null
    if (!current) return null
  }
  return current
}

/** 将 Range 的节点内偏移换算为相对根元素的文本偏移。 */
export function textOffset(root: Element, node: Node, offset: number): number {
  const range = document.createRange()
  range.setStart(root, 0)
  range.setEnd(node, offset)
  return range.toString().length
}

/** 捕获当前非空文字选区和恢复它所需的文本边界。 */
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

/** 将保存的文字边界恢复为当前 DOM 中的 Range。 */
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

/** 返回文字选区在视口内的逐行矩形。 */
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

/** 查找与框选区域相邻、可用于回放时验证布局的元素。 */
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

/** 选择记录框选几何时使用的宿主容器。 */
export function regionContainer(element: Element): Element {
  return normalizationContainer(element)
}

/** 判断宿主元素是否具有可见的布局范围。 */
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
