import { clampRect, combinedRects } from './geometry'
import type { Annotation, NormalizedRect, Screenshot, ViewportRect } from './types'

const PADDING = 24
const SVG_NS = 'http://www.w3.org/2000/svg'
const XHTML_NS = 'http://www.w3.org/1999/xhtml'

type CaptureRect = { crop: ViewportRect; inner?: ViewportRect }

function isIgnored(element: Element): boolean {
  return Boolean(
    element.closest(
      'groupher-widget-host, groupher-widget, groupher-widget-overlay, script, noscript, link, style, base, meta, object, embed, template, source, track, [data-groupher-ignore]',
    ),
  )
}

function overlaps(rect: DOMRect, area: ViewportRect): boolean {
  return (
    rect.left < area.left + area.width &&
    rect.right > area.left &&
    rect.top < area.top + area.height &&
    rect.bottom > area.top
  )
}

function cssText(element: Element, missing: { count: number }): string {
  const computed = getComputedStyle(element)
  let result = ''
  for (let index = 0; index < computed.length; index += 1) {
    const property = computed.item(index)
    const value = computed.getPropertyValue(property)
    if (property.startsWith('--')) continue
    if (/url\(/i.test(value)) {
      missing.count += 1
      continue
    }
    result += `${property}:${value};`
  }
  return `${result}animation:none;transition:none;`
}

function copyValue(source: Element, clone: Element): void {
  if (source instanceof HTMLInputElement && clone instanceof HTMLInputElement) {
    clone.setAttribute('value', source.value)
    if (source.checked) clone.setAttribute('checked', '')
    else clone.removeAttribute('checked')
  }
  if (source instanceof HTMLTextAreaElement && clone instanceof HTMLTextAreaElement) {
    clone.textContent = source.value
  }
  if (source instanceof HTMLSelectElement && clone instanceof HTMLSelectElement) {
    const index = source.selectedIndex
    Array.from(clone.options).forEach((option, optionIndex) => {
      if (optionIndex === index) option.setAttribute('selected', '')
      else option.removeAttribute('selected')
    })
  }
}

function inlineMedia(source: HTMLImageElement | HTMLVideoElement): string | null {
  const video = source instanceof HTMLVideoElement
  if (video ? source.readyState < HTMLMediaElement.HAVE_CURRENT_DATA : !source.complete) return null
  try {
    const canvas = document.createElement('canvas')
    canvas.width = video ? source.videoWidth : source.naturalWidth
    canvas.height = video ? source.videoHeight : source.naturalHeight
    if (!canvas.width || !canvas.height) return null
    const context = canvas.getContext('2d')
    if (!context) return null
    context.drawImage(source, 0, 0)
    return canvas.toDataURL('image/png')
  } catch {
    return null
  }
}

function sanitizeClone(
  sources: Element[],
  clones: Element[],
  missing: { count: number },
  target: ViewportRect,
): void {
  const unavailable = (source: Element, clone: Element) => {
    const rect = source.getBoundingClientRect()
    if (overlaps(rect, target)) {
      throw new Error('选区内的媒体不可读取，未附现场截图。')
    }
    const shell = clone.ownerDocument.createElement('span')
    shell.setAttribute('style', clone.getAttribute('style') ?? '')
    shell.style.display = 'inline-block'
    shell.style.width = rect.width + 'px'
    shell.style.height = rect.height + 'px'
    shell.style.background = '#e5e7eb'
    clone.replaceWith(shell)
    missing.count += 1
  }

  for (let index = 0; index < clones.length; index += 1) {
    const clone = clones[index]
    const source = sources[index]
    if (!source) continue
    if (isIgnored(clone)) {
      clone.remove()
      continue
    }
    copyValue(source, clone)

    if (source instanceof HTMLImageElement || source instanceof HTMLVideoElement) {
      const data = inlineMedia(source)
      if (data) {
        const image =
          source instanceof HTMLVideoElement ? clone.ownerDocument.createElement('img') : clone
        image.setAttribute('style', clone.getAttribute('style') ?? '')
        image.setAttribute('src', data)
        if (image !== clone) clone.replaceWith(image)
      } else {
        unavailable(source, clone)
      }
      continue
    }

    if (source instanceof HTMLCanvasElement && clone instanceof HTMLCanvasElement) {
      try {
        const data = source.toDataURL('image/png')
        const image = document.createElement('img')
        image.src = data
        image.width = source.width
        image.height = source.height
        image.setAttribute('style', clone.getAttribute('style') ?? '')
        clone.replaceWith(image)
      } catch {
        unavailable(source, clone)
      }
      continue
    }

    if (source instanceof HTMLIFrameElement && clone instanceof HTMLIFrameElement) {
      unavailable(source, clone)
      continue
    }

    const style = getComputedStyle(source)
    if (
      style.backgroundImage &&
      style.backgroundImage !== 'none' &&
      style.backgroundImage.includes('url(') &&
      !style.backgroundImage.startsWith('url("data:')
    ) {
      ;(clone as HTMLElement).style.backgroundImage = 'none'
      missing.count += 1
    }
  }
}

function cropFor(annotation: Annotation): ViewportRect {
  if (annotation.type === 'region' && annotation.region) {
    return annotation.region.outerViewport
  }
  if (annotation.type === 'text' && annotation.text) {
    return combinedRects(annotation.text.rects) ?? annotation.viewport
  }
  return annotation.viewport
}

function normalizeInside(rect: ViewportRect, crop: ViewportRect): NormalizedRect {
  return {
    x: (rect.left - crop.left) / crop.width,
    y: (rect.top - crop.top) / crop.height,
    width: rect.width / crop.width,
    height: rect.height / crop.height,
  }
}

/** 在选取时截取指定视口范围，报告受限资源造成的缺失。 */
export async function captureViewport(
  crop: ViewportRect,
  target: ViewportRect,
): Promise<Screenshot> {
  const delay = Number(
    (window as Window & { __GROUPHER_WIDGET_CAPTURE_DELAY__?: number })
      .__GROUPHER_WIDGET_CAPTURE_DELAY__ ?? 0,
  )
  if (
    (window as Window & { __GROUPHER_WIDGET_DISABLE_CAPTURE__?: boolean })
      .__GROUPHER_WIDGET_DISABLE_CAPTURE__
  ) {
    throw new Error('capture disabled for test')
  }

  const viewport = clampRect(crop, { width: window.innerWidth, height: window.innerHeight })
  if (viewport.width < 1 || viewport.height < 1) throw new Error('empty capture rect')

  const frame = {
    width: window.innerWidth,
    height: window.innerHeight,
    x: window.scrollX,
    y: window.scrollY,
    dpr: window.devicePixelRatio || 1,
  }
  const missing = { count: 0 }
  // Keep the layout of siblings, but only copy painted descendants that can
  // contribute pixels to this crop. A positioned child can escape its parent.
  const visible = new Set<Element>()
  // Loaded host FontFace definitions are unavailable inside a serialized SVG image.
  const familyName = (name: string) =>
    name
      .trim()
      .replace(/^['"]|['"]$/g, '')
      .toLowerCase()
  const hostFonts = new Set(
    Array.from(document.fonts)
      .filter((face) => face.status === 'loaded')
      .map((face) => familyName(face.family)),
  )
  function collectVisible(root: ParentNode): void {
    for (const element of root.querySelectorAll('*')) {
      if (isIgnored(element)) continue
      if (element.shadowRoot) collectVisible(element.shadowRoot)
      const rect = element.getBoundingClientRect()
      if (
        !rect.width ||
        !rect.height ||
        rect.right < viewport.left ||
        rect.bottom < viewport.top ||
        rect.left > viewport.left + viewport.width ||
        rect.top > viewport.top + viewport.height
      )
        continue
      for (
        let ancestor: Element | null = element;
        ancestor && !visible.has(ancestor);
        ancestor =
          ancestor.assignedSlot ??
          ancestor.parentElement ??
          (ancestor.getRootNode() as ShadowRoot).host ??
          null
      ) {
        visible.add(ancestor)
      }
    }
  }
  collectVisible(document.body)
  const inert = document.implementation.createHTMLDocument('')
  const clone = inert.createElement('div')
  const sources: Element[] = []
  const clones: Element[] = []
  function copyChildren(source: Element, parent: Element): void {
    const assigned =
      source instanceof HTMLSlotElement ? source.assignedNodes({ flatten: true }) : []
    const children = assigned.length ? assigned : (source.shadowRoot ?? source).childNodes
    for (const child of children) {
      if (!(child instanceof Element)) {
        parent.appendChild(child.cloneNode(false))
        continue
      }
      if (isIgnored(child)) continue
      if (!visible.has(child)) {
        // Preserve the occupied layout slot without decoding off-crop media.
        const style = getComputedStyle(child)
        const shell = document.createElement('div')
        for (const prop of [
          'display',
          'position',
          'inset',
          'width',
          'height',
          'box-sizing',
          'padding',
          'border-width',
          'border-style',
          'margin',
          'flex',
          'order',
          'grid-area',
          'align-self',
          'float',
        ]) {
          shell.style.setProperty(prop, style.getPropertyValue(prop))
        }
        parent.appendChild(shell)
        continue
      }
      // Construct passive nodes without copying resource URLs, event handlers or custom-element constructors.
      const tag = child.localName
      const safeTag = !tag.includes('-') && /^[a-z][a-z0-9]*$/.test(tag)
      const copy =
        child.namespaceURI === SVG_NS &&
        /^(svg|g|path|rect|circle|line|polygon|polyline|ellipse|text)$/.test(tag)
          ? inert.createElementNS(SVG_NS, tag)
          : inert.createElement(safeTag && child.namespaceURI === XHTML_NS ? tag : 'div')
      for (const attr of [
        'viewBox',
        'd',
        'x',
        'y',
        'x1',
        'x2',
        'y1',
        'y2',
        'cx',
        'cy',
        'r',
        'rx',
        'ry',
        'points',
        'width',
        'height',
        'colspan',
        'rowspan',
        'dir',
        'lang',
      ]) {
        const value = child.getAttribute(attr)
        if (value !== null) copy.setAttribute(attr, value)
      }
      if (child instanceof HTMLInputElement && copy instanceof HTMLInputElement)
        copy.type = child.type
      parent.appendChild(copy)
      copy.setAttribute('style', cssText(child, missing))
      if (
        copy instanceof HTMLElement &&
        parent instanceof HTMLElement &&
        (source.scrollLeft || source.scrollTop) &&
        source !== document.body
      ) {
        // SVG serialization drops scroll offsets. Freeze visible child boxes inside the original clip.
        if (getComputedStyle(source).position === 'static') parent.style.position = 'relative'
        const bounds = source.getBoundingClientRect()
        const rect = child.getBoundingClientRect()
        Object.assign(copy.style, {
          position: 'absolute',
          margin: '0',
          inset: 'auto',
          left: rect.left - bounds.left - source.clientLeft + 'px',
          top: rect.top - bounds.top - source.clientTop + 'px',
        })
      }
      if (
        hostFonts.size &&
        getComputedStyle(child)
          .fontFamily.split(',')
          .some((name) => hostFonts.has(familyName(name)))
      ) {
        for (const text of child.childNodes) {
          if (text.nodeType !== Node.TEXT_NODE || !text.textContent?.trim()) continue
          const range = document.createRange()
          range.selectNodeContents(text)
          for (const rect of range.getClientRects()) {
            if (overlaps(rect, target))
              throw new Error('选区文字使用宿主字体，无法可靠还原，未附现场截图。')
            if (overlaps(rect, viewport)) missing.count += 1
          }
        }
      }
      sources.push(child)
      clones.push(copy)
      copyChildren(child, copy)
    }
  }
  copyChildren(document.body, clone)
  sanitizeClone(sources, clones, missing, target)
  // Scrolling is DOM state and is lost when the clone is serialized. Move
  // the children inside the original clipping box without altering layout.
  sources.forEach((source, index) => {
    const { scrollLeft, scrollTop } = source
    const copy = clones[index]
    if ((!scrollLeft && !scrollTop) || !clone.contains(copy) || !(copy instanceof HTMLElement)) {
      return
    }
    copy.style.overflow = 'hidden'
    for (const node of Array.from(copy.childNodes)) {
      if (node.nodeType === Node.TEXT_NODE && node.textContent?.trim()) {
        const span = document.createElement('span')
        node.replaceWith(span)
        span.append(node)
        span.style.display = 'inline-block'
        span.style.translate = `${-scrollLeft}px ${-scrollTop}px`
      } else if (node instanceof HTMLElement || node instanceof SVGElement) {
        const declared = node.style.translate
        // Keep a host-defined translation by composing this offset.
        const axes = declared && declared !== 'none' ? declared.split(/\s+(?![^()]*\))/) : []
        node.style.translate = `calc(${axes[0] ?? '0px'} - ${scrollLeft}px) calc(${axes[1] ?? '0px'} - ${scrollTop}px)${axes[2] ? ` ${axes[2]}` : ''}`
      }
    }
  })

  const root = document.createElementNS(XHTML_NS, 'div')
  root.setAttribute(
    'style',
    `width:${frame.width}px;min-height:${frame.height}px;background:#fff;` +
      `position:relative;left:${-frame.x}px;top:${-frame.y}px;`,
  )
  while (clone.firstChild) root.appendChild(clone.firstChild)

  const svg = document.createElementNS(SVG_NS, 'svg')
  svg.setAttribute('xmlns', SVG_NS)
  svg.setAttribute('width', String(frame.width))
  svg.setAttribute('height', String(frame.height))
  svg.setAttribute('viewBox', `0 0 ${frame.width} ${frame.height}`)
  const foreignObject = document.createElementNS(SVG_NS, 'foreignObject')
  foreignObject.setAttribute('width', '100%')
  foreignObject.setAttribute('height', '100%')
  foreignObject.appendChild(root)
  svg.appendChild(foreignObject)

  // The detached frame is frozen. Let the comment editor paint before encoding.
  await new Promise<void>((resolve) => requestAnimationFrame(() => setTimeout(resolve, 0)))
  const serialized = new XMLSerializer().serializeToString(svg)
  if (Number.isFinite(delay) && delay > 0) {
    await new Promise((resolve) => window.setTimeout(resolve, delay))
  }
  const { encodeScreenshot } = await import('./rasterize')
  return encodeScreenshot(serialized, viewport, frame.dpr, missing.count)
}

/** 根据标注类型截取目标与周围上下文。 */
export async function captureAnnotation(annotation: Annotation): Promise<Screenshot> {
  const target = clampRect(cropFor(annotation), {
    width: window.innerWidth,
    height: window.innerHeight,
  })
  const w = Math.min(320, window.innerWidth)
  const h = Math.min(200, window.innerHeight)
  const crop =
    annotation.type === 'point'
      ? {
          left: Math.max(0, Math.min(target.left - w / 2, window.innerWidth - w)),
          top: Math.max(0, Math.min(target.top - h / 2, window.innerHeight - h)),
          width: w,
          height: h,
        }
      : clampRect(
          {
            left: target.left - PADDING,
            top: target.top - PADDING,
            width: target.width + PADDING * 2,
            height: target.height + PADDING * 2,
          },
          { width: window.innerWidth, height: window.innerHeight },
        )
  if (crop.width < 2 || crop.height < 2) throw new Error('annotation is outside the viewport')

  const screenshot = await captureViewport(
    crop,
    annotation.region?.innerViewport ?? annotation.viewport,
  )
  const innerRect =
    annotation.type === 'region' && annotation.region
      ? annotation.region.innerViewport
      : annotation.type === 'text' && annotation.text
        ? annotation.text.rects[0]
        : annotation.viewport

  if (innerRect) {
    screenshot.inner = normalizeInside(innerRect, crop)
  }
  screenshot.crop = normalizeInside(target, crop)
  return screenshot
}
