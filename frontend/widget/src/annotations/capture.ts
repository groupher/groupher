import { clampRect, combinedRects } from './geometry'
import type { Annotation, NormalizedRect, Screenshot, ViewportRect } from './types'

const PADDING = 24
const SVG_NS = 'http://www.w3.org/2000/svg'
const XHTML_NS = 'http://www.w3.org/1999/xhtml'

type CaptureRect = { crop: ViewportRect; inner?: ViewportRect }

function isIgnored(element: Element): boolean {
  return Boolean(
    element.closest(
      'groupher-widget-host, groupher-widget, groupher-widget-overlay, script, noscript, link, [data-groupher-ignore]',
    ),
  )
}

function cssText(element: Element): string {
  const computed = getComputedStyle(element)
  let result = ''
  for (let index = 0; index < computed.length; index += 1) {
    const property = computed.item(index)
    result += `${property}:${computed.getPropertyValue(property)};`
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

function inlineImage(source: HTMLImageElement): string | null {
  if (!source.complete || !source.naturalWidth) return null
  if (source.currentSrc.startsWith('data:')) return source.currentSrc
  try {
    const canvas = document.createElement('canvas')
    canvas.width = source.naturalWidth
    canvas.height = source.naturalHeight
    const context = canvas.getContext('2d')
    if (!context) return null
    context.drawImage(source, 0, 0)
    return canvas.toDataURL('image/png')
  } catch {
    return null
  }
}

function sanitizeClone(sources: Element[], clones: Element[], missing: { count: number }): void {
  for (let index = 0; index < clones.length; index += 1) {
    const clone = clones[index]
    const source = sources[index]
    if (!source) continue
    if (isIgnored(clone)) {
      clone.remove()
      continue
    }
    copyValue(source, clone)

    if (source instanceof HTMLImageElement && clone instanceof HTMLImageElement) {
      const data = inlineImage(source)
      if (data) {
        clone.removeAttribute('srcset')
        clone.setAttribute('src', data)
      } else {
        clone.remove()
        missing.count += 1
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
        clone.remove()
        missing.count += 1
      }
      continue
    }

    if (
      (source instanceof HTMLVideoElement && clone instanceof HTMLVideoElement) ||
      (source instanceof HTMLIFrameElement && clone instanceof HTMLIFrameElement)
    ) {
      const placeholder = document.createElement('div')
      placeholder.textContent = source instanceof HTMLIFrameElement ? '嵌入内容' : '视频'
      placeholder.setAttribute(
        'style',
        'display:flex;align-items:center;justify-content:center;background:#e5e7eb;color:#6b7280;font:12px sans-serif;',
      )
      placeholder.setAttribute('width', String(source.clientWidth || 120))
      placeholder.setAttribute('height', String(source.clientHeight || 40))
      clone.replaceWith(placeholder)
      missing.count += 1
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
  if (annotation.kind === 'region' && annotation.region) {
    return annotation.region.outerViewport
  }
  if (annotation.kind === 'text' && annotation.text) {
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

async function rasterize(
  svg: string,
  width: number,
  height: number,
): Promise<ImageBitmap | HTMLImageElement> {
  const blob = new Blob([svg], { type: 'image/svg+xml;charset=utf-8' })
  if (typeof createImageBitmap === 'function') {
    try {
      return await createImageBitmap(blob)
    } catch {
      // Fall through to an <img>, which some engines accept for foreignObject.
    }
  }

  const url = await new Promise<string>((resolve, reject) => {
    const reader = new FileReader()
    reader.onload = () => resolve(String(reader.result))
    reader.onerror = () => reject(new Error('cannot read SVG'))
    reader.readAsDataURL(blob)
  })
  return new Promise((resolve, reject) => {
    const image = new Image()
    image.onload = () => resolve(image)
    image.onerror = () => reject(new Error('cannot decode SVG'))
    image.src = url
    void width
    void height
  })
}

/** 将宿主页可见内容裁剪为标注截图。 */
export async function captureViewport(crop: ViewportRect): Promise<Screenshot> {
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
  for (const element of document.body.querySelectorAll('*')) {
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
      ancestor = ancestor.parentElement
    ) {
      visible.add(ancestor)
    }
  }
  const clone = document.createElement('div')
  const sources: Element[] = []
  const clones: Element[] = []
  function copyChildren(source: Element, parent: Element): void {
    for (const child of source.childNodes) {
      if (!(child instanceof Element)) {
        parent.appendChild(child.cloneNode(false))
        continue
      }
      if (isIgnored(child)) continue
      const copy = child.cloneNode(false) as Element
      parent.appendChild(copy)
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
        copy.replaceWith(shell)
        continue
      }
      copy.setAttribute('style', cssText(child))
      sources.push(child)
      clones.push(copy)
      copyChildren(child, copy)
    }
  }
  copyChildren(document.body, clone)
  sanitizeClone(sources, clones, missing)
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

  const width = viewport.width
  const height = viewport.height
  const root = document.createElementNS(XHTML_NS, 'div')
  root.setAttribute(
    'style',
    `width:${frame.width}px;min-height:${frame.height}px;background:#fff;` +
      `transform:translate(${-frame.x}px,${-frame.y}px);transform-origin:top left;`,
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
  const raster = await rasterize(serialized, frame.width, frame.height)
  const dpr = frame.dpr
  const full = document.createElement('canvas')
  full.width = Math.max(1, Math.round(frame.width * dpr))
  full.height = Math.max(1, Math.round(frame.height * dpr))
  const fullContext = full.getContext('2d')
  if (!fullContext) throw new Error('canvas unavailable')
  fullContext.drawImage(raster, 0, 0, full.width, full.height)

  const output = document.createElement('canvas')
  output.width = Math.max(1, Math.round(width * dpr))
  output.height = Math.max(1, Math.round(height * dpr))
  const context = output.getContext('2d')
  if (!context) throw new Error('canvas unavailable')
  const sx = Math.max(0, Math.round(viewport.left * dpr))
  const sy = Math.max(0, Math.round(viewport.top * dpr))
  context.drawImage(full, sx, sy, output.width, output.height, 0, 0, output.width, output.height)

  let dataUrl: string
  try {
    dataUrl = output.toDataURL('image/png')
  } catch {
    throw new Error('screenshot canvas is tainted')
  }

  return {
    status: missing.count ? 'partial' : 'ok',
    dataUrl,
    width,
    height,
    crop: { x: 0, y: 0, width: 1, height: 1 },
    ...(missing.count ? { missing: missing.count } : {}),
  }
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
    annotation.kind === 'point'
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

  const screenshot = await captureViewport(crop)
  const innerRect =
    annotation.kind === 'region' && annotation.region
      ? annotation.region.innerViewport
      : annotation.kind === 'text' && annotation.text
        ? annotation.text.rects[0]
        : annotation.viewport

  if (innerRect) {
    screenshot.inner = normalizeInside(innerRect, crop)
  }
  screenshot.crop = normalizeInside(target, crop)
  return screenshot
}
