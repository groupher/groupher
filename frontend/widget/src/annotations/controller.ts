import { annotationAuthorColor } from '@groupher/contracts/annotation-author'

import { captureAnnotation } from './capture'
import { annotationMatches, mergeContext } from './context'
import {
  anchorBoundaries,
  innerFrameTarget,
  viewportBounds,
  describeElement,
  elementAtPoint,
  elementAttributes,
  eventElement,
  findAnnotationElement,
  findRegionAnchors,
  isOverlayElement,
  objectRoot,
  regionContainer,
  relativeSelector,
  stableSelector,
  textRects,
} from './dom'
import {
  anchorRect,
  clampRect,
  denormalizeRect,
  expandRect,
  liveRegionRect,
  normalizeRect,
  rectOf,
  selectionRect,
} from './geometry'
import { nextAnnotationId, AnnotationOverlay } from './overlay'
import { selectorForContainer } from './region-container'
import { DraftStore } from './storage'
import type {
  Annotation,
  AnnotationAuthor,
  AnnotationView,
  DraftTarget,
  PageContext,
  RegionGeometry,
  ViewportRect,
} from './types'

const ME: AnnotationAuthor = {
  id: 'me',
  name: '我',
  initials: '我',
  color: annotationAuthorColor('me'),
}

export type AnnotationControllerOptions = {
  store: DraftStore
  getContext: () => PageContext | null
  getPublished?: () => Annotation[]
  loadScreenshot?: (ref: string) => Promise<Annotation['screenshot']>
  collapse: () => void
  reopen: () => void
  onDelete: (id: string) => void
  onChange: () => void
}

type DragState = { x: number; y: number; target: Element; pointerId: number }

function viewport(): { width: number; height: number } {
  return { width: window.innerWidth, height: window.innerHeight }
}

function annotationIdentity(context: PageContext, target: Element, host: PageContext | null) {
  return {
    scope: target.closest('[data-groupher-object-key]') ? ('object' as const) : ('page' as const),
    hostObjectKey: host?.businessObjectKey,
    hostStateKey: host?.stateKey,
    origin: window.location.origin,
    pathname: window.location.pathname,
    pageKey: context.pageKey!,
    ...(context.businessObjectKey ? { businessObjectKey: context.businessObjectKey } : {}),
    ...(context.stateKey ? { stateKey: context.stateKey } : {}),
    ...(context.title ? { title: context.title } : {}),
    ...(context.url ? { url: context.url } : {}),
  }
}

export class AnnotationController {
  private options: AnnotationControllerOptions
  private overlay: AnnotationOverlay
  private store: DraftStore
  private mode: 'marking' | 'viewing' = 'viewing'
  private historyId: string | null = null
  private editorOpener = 'point'
  private selectedId: string | null = null
  private hostContext: PageContext | null = null
  private pendingAnchor: { element: Element; bounds: ViewportRect } | null = null
  private pendingAnnotation: Annotation | null = null
  private visibility = true
  private filter: string | null = null
  private drag: DragState | null = null
  private boundaryEvents?: AbortController
  private pageObserver: MutationObserver | null = null
  private cursorSheet: CSSStyleSheet | null = null
  private scrollFrame = 0
  private destroyed = false

  constructor(options: AnnotationControllerOptions) {
    this.options = options
    this.store = options.store
    this.overlay = new AnnotationOverlay({
      onBack: () => this.back(),
      onClose: () => this.close(),
      onTool: () => (this.mode === 'marking' ? this.close() : this.startMarking()),
      onFilter: (author) => this.setFilter(author),
      onVisibility: () => this.toggleVisibility(),
      onClear: () => void this.clear(),
      onSelect: (id) => this.select(id),
      onResize: (id, outer) => void this.resize(id, outer),
    })
  }

  setPageContext(context: PageContext | null): void {
    const previous = this.hostContext
    this.hostContext = context
    if (
      this.overlay.hasComposer &&
      (previous?.pageKey !== context?.pageKey ||
        previous?.businessObjectKey !== context?.businessObjectKey ||
        previous?.stateKey !== context?.stateKey)
    ) {
      this.close()
      return
    }
    this.render()
  }

  startMarking(): void {
    if (this.destroyed) return
    if (!this.options.getContext()?.pageKey) {
      this.overlay.mount()
      document.addEventListener('keydown', this.onKeyDown, true)
      this.overlay.toast('宿主没有提供 pageKey，暂时不能建立页面身份。')
      return
    }
    this.overlay.setSelection(null)
    this.selectedId = null
    this.historyId = null
    this.mode = 'marking'
    this.options.collapse()
    this.overlay.mount()
    document.addEventListener('keydown', this.onKeyDown, true)
    this.installListeners()
    this.render()
    this.overlay.focusControl('point')
  }

  showViewing(): void {
    if (this.destroyed) return
    this.mode = 'viewing'
    this.options.collapse()
    this.overlay.mount()
    document.addEventListener('keydown', this.onKeyDown, true)
    this.installListeners()
    this.render()
  }

  showList(): void {
    this.selectedId = this.historyId = this.filter = null
    this.showViewing()
    this.overlay.openList()
  }

  close(): void {
    if (this.destroyed) return
    this.mode = 'viewing'
    this.installListeners()
    this.selectedId = null
    this.pendingAnchor = null
    this.pendingAnnotation = null
    this.overlay.hideComposer()
    this.drag = null
    this.overlay.setSelection(null)
    this.render()
  }

  back(): void {
    this.mode = 'viewing'
    this.drag = null
    this.pendingAnchor = null
    this.pendingAnnotation = null
    this.removeListeners()
    document.removeEventListener('keydown', this.onKeyDown, true)
    this.overlay.dismiss()
    this.restoreCursor()
    this.overlay.destroy()
    this.options.reopen()
  }

  locate(id: string): void {
    this.showViewing()
    const view = this.currentViews().find((item) => item.annotation.id === id)
    const rect = view?.rects[0]
    if (rect && view.live) {
      window.scrollBy(
        rect.left + rect.width / 2 - innerWidth / 2,
        rect.top + rect.height / 2 - innerHeight / 2,
      )
    }
    this.select(id)
  }

  select(id: string): void {
    if (this.historyId !== id) this.editorOpener = this.overlay.focusedControl ?? 'badge-' + id
    this.selectedId = this.selectedId === id ? null : id
    const view = this.currentViews().find((item) => item.annotation.id === id)
    this.historyId = !view?.live || view.annotation.speechUrl ? this.selectedId : null
    if (this.historyId && view?.annotation.imageRef)
      void this.loadPublishedScreenshot(view.annotation)
    this.render()
    if (view?.live && this.store.draft.annotations.some((item) => item.id === id)) {
      this.edit(id)
      return
    }
    if (view && (!view.live || view.annotation.speechUrl)) {
      if (this.historyId) {
        this.overlay.focusControl('history-close')
        if (!view.live) this.overlay.toast('目标已移动或不在当前页面，保留在历史预览中。')
      } else this.overlay.focusControl(this.editorOpener)
    }
  }

  private async loadPublishedScreenshot(annotation: Annotation): Promise<void> {
    const load = this.options.loadScreenshot
    if (!load || !annotation.imageRef || annotation.screenshot.status !== 'removed') return
    annotation.screenshot.status = 'pending'
    try {
      annotation.screenshot = { ...annotation.screenshot, ...(await load(annotation.imageRef)) }
    } catch {
      annotation.screenshot = { status: 'failed' }
    }
    this.render()
  }

  edit(id: string): void {
    this.mode = 'viewing'
    this.options.collapse()
    this.overlay.mount()
    document.addEventListener('keydown', this.onKeyDown, true)
    this.installListeners()
    this.selectedId = id
    this.render()
    const view = this.currentViews().find((item) => item.annotation.id === id)
    if (!view) return
    if (!view.live) {
      this.historyId = id
      this.render()
      this.overlay.toast('目标已移动，无法在当前页面重开标注，但历史预览仍保留。')
      return
    }
    this.openComposer(view.annotation, this.annotationRect(view))
  }

  async destroy(): Promise<void> {
    this.destroyed = true
    this.removeListeners()
    document.removeEventListener('keydown', this.onKeyDown, true)
    this.overlay.dismiss()
    this.restoreCursor()
    this.overlay.destroy()
    await this.store.flush()
  }

  private currentViews(): AnnotationView[] {
    const context = this.options.getContext()
    const published = this.options.getPublished?.() ?? []
    const origin = window.location.origin
    const annotations = [...published, ...this.store.draft.annotations]

    if (this.pendingAnnotation) annotations.push(this.pendingAnnotation)
    return annotations.map((annotation) => {
      const identityMatches = annotationMatches(annotation, context, origin)
      let live = false
      let rects: ViewportRect[] = []
      let outer: ViewportRect | undefined

      if (annotation === this.pendingAnnotation && this.pendingAnchor) {
        const original = this.pendingAnchor.bounds
        const current = viewportBounds(this.pendingAnchor.element)
        live = true
        rects = [
          {
            ...annotation.viewport,
            left: annotation.point
              ? current.left + current.width * annotation.point.x
              : annotation.viewport.left + current.left - original.left,
            top: annotation.point
              ? current.top + current.height * annotation.point.y
              : annotation.viewport.top + current.top - original.top,
          },
        ]
      } else if (identityMatches) {
        if (annotation.type === 'element' || annotation.type === 'point') {
          const element = findAnnotationElement(annotation, this.watchBoundary)
          if (element) {
            live = true
            const rect = rectOf(viewportBounds(element))
            rects = annotation.point
              ? [
                  {
                    left: rect.left + rect.width * annotation.point.x,
                    top: rect.top + rect.height * annotation.point.y,
                    width: 1,
                    height: 1,
                  },
                ]
              : [rect]
          }
        } else if (annotation.type === 'region' && annotation.region) {
          const root = findAnnotationElement(annotation) && objectRoot(annotation)
          const rect = root && liveRegionRect(annotation.region, root)
          if (rect) {
            live = true
            rects = [rect]
            const bounds = anchorRect(annotation.region.containerSelector, root)
            outer = bounds ? denormalizeRect(annotation.region.outer, bounds) : undefined
          }
        } else if (annotation.type === 'text' && annotation.text) {
          const root = objectRoot(annotation)
          const rectsLive = root ? textRects(annotation.text, root) : null
          if (rectsLive?.length) {
            live = true
            rects = rectsLive
          }
        }
      }

      return {
        annotation,
        live,
        history: !live,
        rects,
        ...(outer ? { outer } : {}),
        selected: this.selectedId === annotation.id,
      }
    })
  }

  private render(): void {
    if (this.destroyed) return
    const views = this.currentViews()
    const authors = new Map<string, { id: string; name: string; initials: string }>()
    const published = this.options.getPublished?.() ?? []
    for (const annotation of published) {
      const author = annotation.author
      if (!authors.has(author.id))
        authors.set(author.id, { id: author.id, name: author.name, initials: author.initials })
    }
    const state = {
      mode: this.mode,
      views,
      visibility: this.visibility,
      filter: this.filter,
      authors: Array.from(authors.values()),
      count: published.length,
      draftCount: this.store.draft.annotations.length,
      storageStatus: this.store.storageStatus,
      context: this.options.getContext(),
      selectedId: this.selectedId,
      historyId: this.historyId,
      pendingId: this.pendingAnnotation?.id ?? null,
    }
    if (this.mode === 'marking' && !this.cursorSheet) {
      this.cursorSheet = new CSSStyleSheet()
      this.cursorSheet.replaceSync(
        'html, body, body * { cursor: crosshair !important; } iframe { pointer-events: none !important; }',
      )
      document.adoptedStyleSheets = [...document.adoptedStyleSheets, this.cursorSheet]
    }
    if (this.mode === 'viewing') this.restoreCursor()
    this.overlay.setState(state)
    if (this.mode === 'viewing') this.overlay.setSelection(null)
  }

  private restoreCursor(): void {
    if (!this.cursorSheet) return
    document.adoptedStyleSheets = document.adoptedStyleSheets.filter(
      (sheet) => sheet !== this.cursorSheet,
    )
    this.cursorSheet = null
  }

  private watchBoundary = (root: Document | ShadowRoot): void => {
    if (!this.pageObserver || !this.boundaryEvents) return
    this.pageObserver.observe(root, { childList: true, subtree: true, attributes: true })
    root.addEventListener('scroll', this.onScroll, {
      capture: true,
      signal: this.boundaryEvents.signal,
    })
    root.addEventListener('load', this.onFrameLoad, {
      capture: true,
      signal: this.boundaryEvents.signal,
    })
  }

  private onFrameLoad = (event: Event): void => {
    if ((event.target as Element | null)?.localName === 'iframe') this.onScroll()
  }

  private installListeners(): void {
    this.removeListeners()
    window.addEventListener('scroll', this.onScroll, true)
    window.addEventListener('resize', this.onScroll)
    this.boundaryEvents = new AbortController()
    document.addEventListener('load', this.onFrameLoad, {
      capture: true,
      signal: this.boundaryEvents.signal,
    })
    this.pageObserver = new MutationObserver(() => {
      if (
        this.store.draft.annotations.length ||
        this.pendingAnnotation ||
        this.options.getPublished?.().length
      )
        this.onScroll()
    })
    this.pageObserver.observe(document.body, {
      subtree: true,
      childList: true,
      attributes: true,
      attributeFilter: [
        'hidden',
        'open',
        'class',
        'data-groupher-object-key',
        'data-groupher-state-key',
      ],
    })
    if (this.mode !== 'marking') return
    document.addEventListener('pointerdown', this.onPointerDown, true)
    document.addEventListener('pointermove', this.onPointerMove, true)
    document.addEventListener('pointerup', this.onPointerUp, true)
    document.addEventListener('pointercancel', this.onPointerCancel, true)
    document.addEventListener('click', this.onClick, true)
  }

  private removeListeners(): void {
    this.boundaryEvents?.abort()
    this.pageObserver?.disconnect()
    this.pageObserver = null
    window.cancelAnimationFrame(this.scrollFrame)
    this.scrollFrame = 0
    document.removeEventListener('pointerdown', this.onPointerDown, true)
    document.removeEventListener('pointermove', this.onPointerMove, true)
    document.removeEventListener('pointerup', this.onPointerUp, true)
    document.removeEventListener('pointercancel', this.onPointerCancel, true)
    document.removeEventListener('click', this.onClick, true)

    window.removeEventListener('scroll', this.onScroll, true)
    window.removeEventListener('resize', this.onScroll)
  }

  private eventIsOverlay(event: Event): boolean {
    return event
      .composedPath()
      .some(
        (node) =>
          node instanceof Element &&
          (node.tagName === 'GROUPHER-WIDGET-OVERLAY' ||
            node.tagName === 'GROUPHER-WIDGET' ||
            node.tagName === 'GROUPHER-WIDGET-HOST'),
      )
  }

  private onPointerDown = (event: PointerEvent): void => {
    if (this.mode !== 'marking' || event.button !== 0) return
    if (this.eventIsOverlay(event)) return
    let target = eventElement(event)
    // Frame contents have their own event stream. During selection the parent receives
    // the pointer, then hit-tests once with the frame's normal pointer behavior.
    if (this.cursorSheet && document.querySelector('iframe')) {
      this.cursorSheet.disabled = true
      try {
        const hit = document.elementFromPoint(event.clientX, event.clientY)
        if (hit instanceof HTMLIFrameElement)
          target = innerFrameTarget(hit, event.clientX, event.clientY)
      } finally {
        this.cursorSheet.disabled = false
      }
    }
    if (!target || isOverlayElement(target)) return

    if (!event.isPrimary) return
    event.preventDefault()
    event.stopImmediatePropagation()
    this.drag = { x: event.clientX, y: event.clientY, target, pointerId: event.pointerId }
  }

  private onPointerMove = (event: PointerEvent): void => {
    if (!this.drag || event.pointerId !== this.drag.pointerId) return
    if (Math.hypot(event.clientX - this.drag.x, event.clientY - this.drag.y) < 5) return
    this.overlay.setSelection(selectionRect(this.drag, { x: event.clientX, y: event.clientY }))
  }

  private onPointerCancel = (): void => {
    this.drag = null
    this.overlay.setSelection(null)
  }

  private onPointerUp = (event: PointerEvent): void => {
    const start = this.drag
    if (!start || event.pointerId !== start.pointerId) return
    this.onPointerCancel()
    event.preventDefault()
    event.stopImmediatePropagation()
    const end = { x: event.clientX, y: event.clientY }
    if (Math.hypot(end.x - start.x, end.y - start.y) < 5) {
      this.addPoint(start.target, start)
    } else {
      const rect = selectionRect(start, end)
      this.addRegion(
        clampRect(
          { ...rect, width: Math.max(1, rect.width), height: Math.max(1, rect.height) },
          viewport(),
        ),
      )
    }
  }

  private onClick = (event: MouseEvent): void => {
    if (this.mode !== 'marking' || this.eventIsOverlay(event)) return
    event.preventDefault()
    event.stopPropagation()
    event.stopImmediatePropagation()
  }

  private onKeyDown = (event: KeyboardEvent): void => {
    if (event.key !== 'Escape') return
    event.preventDefault()
    event.stopImmediatePropagation()
    if (this.overlay.closeSettings()) return
    if (this.historyId) {
      this.select(this.historyId)
      return
    }
    if (this.overlay.hasComposer && this.selectedId) {
      this.close()
      this.overlay.focusControl(this.editorOpener)
      return
    }
    if (this.overlay.closeList()) return
    this.selectedId = null
    this.overlay.dismiss()
    this.close()
  }

  private onScroll = (): void => {
    if (this.mode !== 'viewing' && this.mode !== 'marking') return
    if (this.scrollFrame) return
    this.scrollFrame = window.requestAnimationFrame(() => {
      this.scrollFrame = 0
      this.render()
    })
  }

  private addPoint(element: Element, position: DragState): void {
    const context = mergeContext(this.options.getContext(), element)
    if (!context) return this.overlay.toast('宿主没有提供 pageKey，暂时不能建立页面身份。')
    const container = regionContainer(element)
    const rect = viewportBounds(element)
    if (rect.width < 1 || rect.height < 1) {
      this.overlay.toast('这个元素当前不可见，换一个目标试试。')
      return
    }
    const annotation: Annotation = {
      id: nextAnnotationId(),
      schemaVersion: 1,
      draftId: this.store.draft.key,
      author: ME,
      type: 'point',
      note: '',
      createdAt: new Date().toISOString(),
      identity: annotationIdentity(context, element ?? document.body, this.options.getContext()),
      target: {
        boundaries: anchorBoundaries(element),
        name: describeElement(element),
        text: (element.textContent ?? '').replace(/\s+/g, ' ').trim().slice(0, 160),
        selector: stableSelector(element),
        relativeSelector: relativeSelector(element, container),
        attributes: elementAttributes(element),
      },
      viewport: { left: position.x, top: position.y, width: 1, height: 1 },
      point: { x: (position.x - rect.left) / rect.width, y: (position.y - rect.top) / rect.height },
      scroll: { x: window.scrollX, y: window.scrollY },
      devicePixelRatio: window.devicePixelRatio || 1,
      element: {
        relativeSelector: relativeSelector(element, container),
        rect: rectOf(rect),
        shadow: element.getRootNode() instanceof ShadowRoot,
      },
      screenshot: { status: 'pending' },
    }
    this.openComposerForNew(annotation, annotation.viewport, element)
  }

  private addRegion(selection: ViewportRect): void {
    const element = elementAtPoint(
      selection.left + selection.width / 2,
      selection.top + selection.height / 2,
    )
    const context = mergeContext(this.options.getContext(), element ?? document.body)
    if (!context) return this.overlay.toast('宿主没有提供 pageKey，暂时不能建立页面身份。')
    const container = regionContainer(element ?? document.body)
    const containerRect = rectOf(container.getBoundingClientRect())
    const outerViewport = expandRect(selection, 8)
    const anchors = findRegionAnchors(selection, container)
    const geometry: RegionGeometry = {
      containerSelector: selectorForContainer(container) || stableSelector(container),
      containerViewport: containerRect,
      inner: normalizeRect(selection, containerRect),
      innerViewport: selection,
      outer: normalizeRect(outerViewport, containerRect),
      outerViewport,
      anchors,
    }

    const annotation: Annotation = {
      id: nextAnnotationId(),
      schemaVersion: 1,
      draftId: this.store.draft.key,
      author: ME,
      type: 'region',
      note: '',
      createdAt: new Date().toISOString(),
      identity: annotationIdentity(context, element ?? document.body, this.options.getContext()),
      target: {
        name: '区域',
        selector: stableSelector(element ?? document.body),
      },
      viewport: selection,
      scroll: { x: window.scrollX, y: window.scrollY },
      devicePixelRatio: window.devicePixelRatio || 1,
      region: geometry,
      screenshot: { status: 'pending' },
    }
    this.openComposerForNew(annotation, selection, container)
  }

  private openComposerForNew(annotation: Annotation, rect: ViewportRect, anchor: Element): void {
    this.mode = 'viewing'
    this.editorOpener = 'point'
    this.pendingAnchor = { element: anchor, bounds: rectOf(viewportBounds(anchor)) }
    this.pendingAnnotation = annotation
    this.selectedId = annotation.id
    this.render()
    this.openComposer(annotation, rect)
    void this.capture(annotation)
  }

  private openComposer(annotation: Annotation, rect: ViewportRect): void {
    this.overlay.showComposer({
      rect,
      note: annotation.note,
      onDelete: this.store.draft.annotations.includes(annotation)
        ? () => {
            this.options.onDelete(annotation.id)
            this.close()
          }
        : undefined,
      onDismiss: () => {
        this.close()
        this.overlay.focusControl(this.editorOpener)
      },
      onSave: (note) => {
        this.selectedId = null
        annotation.note = note
        if (this.pendingAnnotation === annotation) {
          this.store.draft.annotations.push(annotation)
          this.pendingAnchor = null
          this.pendingAnnotation = null
        }
        this.store.touch()
        this.options.onChange()
        this.render()
        this.overlay.focusControl(this.editorOpener)
      },
    })
  }

  private async capture(annotation: Annotation, frame = annotation): Promise<void> {
    const token = annotation.screenshot
    let screenshot: Annotation['screenshot']
    try {
      screenshot = await captureAnnotation(frame)
    } catch (error) {
      screenshot = { status: 'failed', error: error instanceof Error ? error.message : '截图失败' }
    }
    if (annotation.screenshot !== token) return
    const captured = { ...annotation, screenshot }
    const saved = this.store.draft.annotations
    const annotations = saved.includes(annotation)
      ? saved.map((item) => (item === annotation ? captured : item))
      : [...saved, captured]
    if (this.store.fitsDraft({ annotations })) annotation.screenshot = screenshot
    else {
      const message = '草稿容量上限为 30 MiB，请移除附件后重试截图。'
      annotation.screenshot = { status: 'failed', error: message }
      this.overlay.toast(message)
    }
    if (!this.store.draft.annotations.includes(annotation)) return
    this.store.touch()
    this.options.onChange()
    this.render()
  }

  private async resize(id: string, outer: ViewportRect): Promise<void> {
    const annotation = this.store.draft.annotations.find((item) => item.id === id)
    if (!annotation?.region) return
    const clamped = clampRect(outer, viewport())
    const root = findAnnotationElement(annotation) && objectRoot(annotation)
    const bounds = root && anchorRect(annotation.region.containerSelector, root)
    const inner = root && liveRegionRect(annotation.region, root)
    if (!bounds || !inner) return
    annotation.region.outer = normalizeRect(clamped, bounds)
    annotation.region.outerViewport = clamped
    this.store.touch()
    this.options.onChange()
    this.render()
    annotation.screenshot = { status: 'pending' }
    await this.capture(annotation, {
      ...annotation,
      region: { ...annotation.region, innerViewport: inner, containerViewport: bounds },
    })
  }

  private annotationRect(view: AnnotationView): ViewportRect {
    return view.rects[0] ?? view.annotation.viewport
  }

  private setFilter(author: string | null): void {
    this.filter = this.filter === author ? null : author
    this.render()
  }

  private toggleVisibility(): void {
    this.visibility = !this.visibility
    this.render()
  }

  private async clear(): Promise<void> {
    await this.store.clear()
    this.selectedId = null
    this.options.onChange()
    this.render()
    this.overlay.toast('本次标注已清除。', {
      label: '撤销',
      run: () => {
        void this.store.undoClear().then(() => {
          this.options.onChange()
          this.render()
        })
      },
    })
  }
}

/** 返回当前草稿目标的显示名称。 */
export function targetLabel(target: DraftTarget): string {
  return target.label
}

export { ME as annotationAuthor, denormalizeRect }
