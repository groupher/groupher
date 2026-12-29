import { annotationAuthorColor } from '@groupher/contracts/annotation-author'

import { annotationLabels } from './types'
import type { AnnotationType, AnnotationView, PageContext, ViewportRect } from './types'

export type OverlayState = {
  mode: 'marking' | 'viewing'
  views: AnnotationView[]
  visibility: boolean
  filter: string | null
  authors: { id: string; name: string; initials: string }[]
  count: number
  draftCount: number
  storageStatus: 'saved' | 'temporary'
  context: PageContext | null
  pendingId: string | null
  historyId: string | null
  selectedId: string | null
}

type ComposerOptions = {
  rect: ViewportRect
  note: string
  onDelete?: () => void
  onDismiss: () => void
  onSave: (note: string) => void
}

type OverlayCallbacks = {
  onBack: () => void
  onClose: () => void
  onTool: () => void
  onFilter: (authorId: string | null) => void
  onVisibility: () => void
  onClear: () => void
  onSelect: (id: string) => void
  onResize: (id: string, outer: ViewportRect) => void
}

const CSS = `
  :host { all: initial; }
  * { box-sizing: border-box; }
  .overlay { position: fixed; inset: 0; pointer-events: none; z-index: 2147483646;
    font: 13px/1.4 -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif; color: #17202a; }
  .toolbar, .list, .popover, .toast { pointer-events: auto; }
  button { font: inherit; color: inherit; border: 0; background: transparent; cursor: pointer; }
  .toolbar { position:fixed; bottom:max(20px,env(safe-area-inset-bottom)); left:50%; transform:translateX(-50%);
    display:flex; align-items:center; gap:2px; padding:5px 7px; border-radius:999px;
    background:#272729; color:#dddde1; border:1px solid #ffffff24;
    box-shadow:0 3px 12px #0003, inset 0 1px #ffffff08; z-index:2; cursor:grab; }
  [data-dock="top"] .toolbar { top:20px; bottom:auto; }
  [data-dock="top"] :is(.settings,.list) { top:74px; bottom:auto; }
  :is([data-dock="right"],[data-dock="left"]) :is(.toolbar,.list,.settings) { top:50%; bottom:auto; left:auto; right:74px; transform:translateY(-50%); }
  :is([data-dock="right"],[data-dock="left"]) .toolbar { right:20px; flex-direction:column; padding:7px 5px; }
  [data-dock="right"] .toolbar { right:calc(max(var(--groupher-widget-offset-inline, 20px), env(safe-area-inset-right)) + 28px); transform:translate(50%, -50%); }
  [data-dock="left"] :is(.toolbar,.settings,.list) { right:auto; left:74px; }
  [data-dock="left"] .toolbar { left:20px; }
  :is([data-dock="right"],[data-dock="left"]) .sep { width:16px; height:1px; margin:4px 0; }
  :is([data-dock="right"],[data-dock="left"]) .avatars { flex-direction:column; }
  .toolbar button { width:30px; height:30px; padding:0; display:inline-grid; place-items:center; border-radius:50%; position:relative; }
  .toolbar .grip { color:#89898c; font-size:12px; padding:0 2px; }
  .toolbar svg { width:17px; height:17px; }
  .toolbar button:hover,.toolbar button[aria-pressed="true"]:not(.avatar) { background:#48484d; color:white; }
  button:focus-visible { outline:2px solid #80b6ff; outline-offset:2px; }
  .sep { height:16px; width:1px; background:#ffffff26; margin:0 4px; }
  .avatars { display:flex; max-width:90px; overflow:auto; }
  .toolbar .avatar { width:23px; height:23px; flex:none; font-size:10px; color:white; margin:0 2px; }
  .count { position:absolute; right:0; top:-2px; border-radius:8px; padding:0 3px; font:600 9px/13px system-ui; background:#4285ec; color:white; }
  .list[hidden] { display:none; }
  .box { position: fixed; pointer-events: none; }
  .box.active { outline: 2px solid var(--c); border-radius: 5px; }
  .box.history { display: none; }
  .box .badge { position:absolute; right:0; bottom:100%; transform:translate(50%,-2px); pointer-events:auto; background:var(--c); color:white;
    border:1.5px solid white; box-shadow:0 1px 4px #0003; border-radius:50% 50% 50% 4px;
    min-width:25px; height:25px; padding:0 5px; font:600 12px/1 system-ui; }
  .badge:is(:hover,:focus-visible)::after { content:attr(aria-label); position:absolute; top:100%; right:0;
    background:#272729; color:white; padding:7px 10px; border-radius:7px; width:max-content; max-width:220px; line-height:1.4; }
  .outer { position: fixed; border: 1px dashed var(--c); pointer-events: none; opacity: .55; }
  .outer.selected { opacity: 1; }
  .handle { position: fixed; width: 10px; height: 10px; margin: -5px 0 0 -5px; border-radius: 2px;
    background: #fff; border: 1.5px solid var(--c); pointer-events: auto; touch-action: none; }
  .handle[data-edge="nw"] { cursor: nwse-resize; } .handle[data-edge="n"] { cursor: ns-resize; }
  .handle[data-edge="ne"] { cursor: nesw-resize; } .handle[data-edge="e"] { cursor: ew-resize; }
  .handle[data-edge="se"] { cursor: nwse-resize; } .handle[data-edge="s"] { cursor: ns-resize; }
  .handle[data-edge="sw"] { cursor: nesw-resize; } .handle[data-edge="w"] { cursor: ew-resize; }
  .selection { position: fixed; border: 1.5px dashed #2563eb; pointer-events: none; }
  .list { position: fixed; left: 50%; transform:translateX(-50%); bottom: 74px; width: min(320px, calc(100vw - 28px));
    max-height: min(420px, 55vh); display: flex; flex-direction: column; background: #fff;
    border: 1px solid rgba(15,23,42,.14); border-radius: 12px; box-shadow: 0 12px 34px rgba(15,23,42,.18);
    overflow: hidden; }
  .list-head { display: flex; align-items: center; justify-content: space-between; padding: 9px 11px;
    border-bottom: 1px solid #eef2f7; font-weight: 600; }
  .list-head small { font-weight: 400; color: #64748b; }
  .rows { overflow: auto; padding: 4px; }
  .row { width: 100%; display: flex; gap: 8px; padding: 7px; border-radius: 8px; text-align: left; }
  .row:hover { background: #f8fafc; }
  .row[aria-current="true"] { background: #eef4ff; }
  .row .dot { width: 7px; height: 7px; border-radius: 50%; margin-top: 6px; flex: none; }
  .row .body { min-width: 0; flex: 1; }
  .row .note { font-size: 12px; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
  .row .meta { font-size: 10px; color: #64748b; display: flex; gap: 5px; margin-top: 2px; }
  .empty { padding: 18px 12px; color: #64748b; text-align: center; font-size: 12px; }
  .popover { z-index:3; position: fixed; width: 280px; padding: 10px; background: #fff; border: 1px solid #dbe3ed;
    border-radius: 10px; box-shadow: 0 14px 38px rgba(15,23,42,.22); }
  .popover.comment-input { color-scheme:inherit; display:flex; align-items:center; gap:6px; width:min(252px,calc(100vw - 16px)); min-height:40px; padding:5px 5px 5px 13px;
    background:#fff; color:#28282b; border:1px solid #e8eaed;
    border-radius:10px; box-shadow:0 12px 32px -8px rgb(15 23 42 / 0.16); }
  .comment-input textarea { flex:1; min-width:0; height:22px; max-height:min(40vh,220px); resize:none; border:0; background:transparent; color:inherit; font:inherit; line-height:22px; padding:0; outline:none; }
  .comment-input:focus-within { border-color:#dadde2; }
  .comment-input .save { align-self:flex-end; flex:none; display:grid; place-items:center; width:28px; height:28px; border-radius:50%; background:#303032; color:white; }
  .comment-input.editing { display:grid; gap:10px; padding:10px; }
  .editing textarea, .comment-input.multiline textarea { width:100%; }
  .comment-input.multiline { display:grid; grid-template-columns:minmax(0,1fr); }
  .comment-input.multiline > .save { justify-self:end; }
  .edit-actions { display:flex; align-items:center; gap:6px; justify-content:flex-end; }
  .edit-actions button { background:transparent; color:inherit; border-radius:7px; padding:4px 9px; }
  .edit-actions [data-delete] { margin-right:auto; display:grid; place-items:center start; padding-left:0; min-width:28px; }
  .edit-actions [data-cancel] { border:0; }
  .edit-actions .save { width:auto; border-radius:7px; }
  .comment-input svg { width:16px; height:16px; }
  :host-context([data-theme="dark"]) .comment-input { color-scheme:dark; }
  :host-context([data-theme="light"]) .comment-input { color-scheme:light; }
  .toast { position: fixed; bottom: 20px; left: 50%; transform: translateX(-50%); display: flex;
    align-items: center; gap: 10px; padding: 8px 12px; border-radius: 8px; background: #17202a;
    color: #fff; box-shadow: 0 8px 26px rgba(15,23,42,.28); font-size: 12px; }
  .toast button { color: #93c5fd; font-weight: 600; }
  .warn { color: #b45309; }
  .history-preview { position: fixed; top: 62px; right: 14px; width: min(360px, calc(100vw - 28px));
    max-height: min(56vh, 520px); overflow: auto; padding: 10px; background: #fff;
    border: 1px solid rgba(15,23,42,.14); border-radius: 12px; box-shadow: 0 12px 34px rgba(15,23,42,.18);
    pointer-events: auto; }
  .history-head { display: flex; align-items: center; justify-content: space-between;
    margin-bottom: 8px; font-weight: 600; }
  .history-head button { color: #64748b; font-size: 12px; }
  .history-media { position: relative; width: 100%; overflow: hidden; border-radius: 7px;
    background: #f1f5f9; }
  .history-media img { display: block; width: 100%; height: 100%; object-fit: contain; }
  .history-inner { position: absolute; border: 2px solid #dc2626; border-radius: 2px;
    box-shadow: 0 0 0 1px #fff inset; pointer-events: none; }
  .history-meta { display: flex; flex-direction: column; gap: 3px; margin-top: 8px;
    color: #64748b; font-size: 11px; }
  .history-point { min-width:10px; min-height:10px; border-radius:50%; transform:translate(-50%, -50%); background:#2563eb; }
  .settings { position: fixed; bottom: 74px; left: 50%; transform: translateX(-50%);
    width: min(330px, calc(100vw - 24px)); }
  .settings-row { display: flex; align-items: center; justify-content: space-between;
    gap: 10px; padding: 5px 0; border-bottom: 1px solid #f1f5f9; font-size: 12px; }
  .settings-row span { color: #64748b; }
  .settings-row strong { font-weight: 500; text-align: right; overflow-wrap: anywhere; }
  .settings-actions { display: flex; justify-content: flex-end; margin-top: 9px; }
  .settings-actions button { height: 28px; padding: 0 10px; border-radius: 6px; background: #17202a;
    color: #fff; }
  @media (max-width: 640px) {
    .toolbar .mode, .toolbar .sep.optional { display: none; }
    .list { bottom: 76px; max-height: 42vh; }
    .popover { width: min(280px, calc(100vw - 24px)); }
  }
`

let sequence = 0

function escapeHtml(value: string): string {
  return value.replace(/[&<>"']/g, (character) => {
    switch (character) {
      case '&':
        return '&amp;'
      case '<':
        return '&lt;'
      case '>':
        return '&gt;'
      case '"':
        return '&quot;'
      default:
        return '&#39;'
    }
  })
}

export class AnnotationOverlay {
  private host: HTMLElement
  private shadow: ShadowRoot
  private root: HTMLElement
  private callbacks: OverlayCallbacks
  private state: OverlayState | null = null
  private composerEvents?: AbortController
  private composer: HTMLElement | null = null
  private toastTimer: number | undefined
  private manualFraming = false
  private resize: {
    id: string
    edge: string
    startX: number
    startY: number
    outer: ViewportRect
    current: ViewportRect
  } | null = null
  private toolbarDrag: {
    pointerId: number
    startX: number
    startY: number
    left: number
    top: number
    moved: boolean
  } | null = null
  private listOpen = false
  private suppressToolbarClick = false

  constructor(callbacks: OverlayCallbacks) {
    this.callbacks = callbacks
    this.host = document.createElement('groupher-widget-overlay')
    this.host.setAttribute('data-groupher-annotation-overlay', '')
    this.shadow = this.host.attachShadow({ mode: 'open' })
    const sheet = new CSSStyleSheet()
    sheet.replaceSync(CSS)
    this.shadow.adoptedStyleSheets = [sheet]
    this.root = document.createElement('div')
    this.root.className = 'overlay'
    this.root.innerHTML =
      '<div class="toolbar" role="toolbar" aria-label="页面标注工具栏"></div>' +
      '<div class="boxes"></div><div class="selection"></div><div class="list"></div><div class="toast-slot"></div>'
    this.shadow.appendChild(this.root)
    const toolbar = this.root.querySelector('.toolbar') as HTMLElement
    let dock = 'right'
    try {
      this.manualFraming = localStorage.getItem('groupher:annotation-manual-framing') === 'true'
      dock = localStorage.getItem('groupher:annotation-toolbar-position') || dock
    } catch {
      /* Storage is optional. */
    }
    this.applyDock(dock)
    toolbar.addEventListener('click', this.onToolbarClick)
    toolbar.addEventListener('pointerdown', this.onToolbarPointerDown)
    toolbar.addEventListener('pointermove', this.onToolbarPointerMove)
    toolbar.addEventListener('pointerup', this.endToolbarDrag)
    toolbar.addEventListener('pointercancel', this.endToolbarDrag)
    this.root.querySelector('.list')?.addEventListener('click', this.onListClick)
  }

  mount(): void {
    if (!this.host.isConnected) document.body.appendChild(this.host)
  }

  destroy(): void {
    this.hideComposer()
    this.host.remove()
  }

  setState(state: OverlayState): void {
    const focused = this.shadow.activeElement
    const focusKey = focused instanceof HTMLElement ? focused.dataset.focusKey : undefined
    this.state = state
    this.renderToolbar()
    if (!this.resize) this.renderBoxes()
    this.positionComment()
    this.renderList()
    this.renderHistory()
    if (focusKey && !focused?.isConnected) this.focusControl(focusKey)
  }

  get focusedControl(): string | undefined {
    return (this.shadow.activeElement as HTMLElement | null)?.dataset.focusKey
  }

  focusControl(key: string): void {
    this.root
      .querySelector<HTMLElement>(`[data-focus-key="${window.CSS.escape(key)}"]`)
      ?.focus({ preventScroll: true })
  }

  openList(): void {
    this.listOpen = true
    this.renderToolbar()
    this.renderList()
    this.focusControl('list')
  }

  closeList(): boolean {
    if (!this.listOpen) return false
    this.listOpen = false
    this.renderToolbar()
    this.renderList()
    this.focusControl('list')
    return true
  }

  private toolbar(): HTMLElement {
    return this.root.querySelector('.toolbar') as HTMLElement
  }

  private boxes(): HTMLElement {
    return this.root.querySelector('.boxes') as HTMLElement
  }

  private selection(): HTMLElement {
    return this.root.querySelector('.selection') as HTMLElement
  }

  private list(): HTMLElement {
    return this.root.querySelector('.list') as HTMLElement
  }

  private renderToolbar(): void {
    if (!this.state) return
    const state = this.state
    const authors = state.authors
      .map(
        (author) =>
          `<button class="avatar" data-author="${escapeHtml(author.id)}" aria-pressed="${state.filter === author.id}" ` +
          `title="只看 ${escapeHtml(author.name)}" style="background:${annotationAuthorColor(author.id)}">${escapeHtml(author.initials)}</button>`,
      )
      .join('')

    const button = (attribute: string, label: string, path: string, extra = '') =>
      `<button ${attribute} title="${label}" aria-label="${label}"><svg aria-hidden="true" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round"><path d="${path}"/></svg>${extra}</button>`
    this.toolbar().innerHTML = [
      '<span class="grip" title="拖动工具栏" aria-hidden="true">⠿</span>',
      button('data-action="back"', '返回 Widget', 'M14 5l-7 7 7 7'),
      '<span class="sep"></span>',
      button(
        `data-tool="point" aria-pressed="${state.mode === 'marking'}"`,
        '标注',
        'M5 3l14 10-7 1-3 7z',
      ),
      '<span class="sep"></span>',
      button(
        `data-action="list" aria-expanded="${this.listOpen}"`,
        '标注评论',
        'M20 12a8 8 0 01-8 8H4l1-5a8 8 0 1115-3z',
        state.count ? `<small class="count">${state.count}</small>` : '',
      ),
      button(
        'data-action="visibility"',
        state.visibility ? '隐藏标记' : '显示标记',
        state.visibility
          ? 'M2 12s4-7 10-7 10 7 10 7-4 7-10 7S2 12 2 12z M15 12a3 3 0 11-6 0 3 3 0 016 0'
          : 'M3 3l18 18M2 12s4-7 10-7m10 7s-4 7-10 7',
      ),
      state.draftCount ? `<small>草稿 +${state.draftCount}</small>` : '',
      authors ? `<div class="avatars">${authors}</div>` : '',
      button('data-action="settings"', '标注设置', 'M4 8h6m4 0h6M4 16h10m4 0h2M10 5v6m6 2v6'),
      state.storageStatus === 'temporary' ? '<small>仅本页暂存</small>' : '',
    ].join('')
    for (const control of this.toolbar().querySelectorAll('button')) {
      control.dataset.focusKey =
        control.dataset.action ?? control.dataset.tool ?? 'author-' + control.dataset.author
    }
  }

  dismiss(): void {
    this.listOpen = false
    this.hideComposer()
    this.setSelection(null)
    this.root.querySelector('.toast-slot')?.replaceChildren()
  }

  private renderBoxes(): void {
    if (!this.state) return
    const state = this.state
    const boxes = this.boxes()
    boxes.innerHTML = ''
    for (const view of state.views) {
      if (!view.live) continue
      const pending = view.annotation.id === state.pendingId
      if (
        !pending &&
        (!state.visibility || (state.filter && view.annotation.author.id !== state.filter))
      )
        continue
      const color = annotationAuthorColor(view.annotation.author.id)
      for (const rect of view.rects) {
        const box = document.createElement('div')
        box.className = view.selected ? 'box active' : 'box'
        box.dataset.annotationId = view.annotation.id
        box.style.cssText = `left:${rect.left}px;top:${rect.top}px;width:${rect.width}px;height:${rect.height}px;--c:${color}`
        if (rect === view.rects[0]) {
          const badge = document.createElement('button')
          badge.className = 'badge'
          badge.dataset.focusKey = 'badge-' + view.annotation.id
          badge.textContent = String(state.views.indexOf(view) + 1)
          badge.setAttribute(
            'aria-label',
            view.annotation.note || annotationLabels[view.annotation.type],
          )
          badge.addEventListener('click', () => this.callbacks.onSelect(view.annotation.id))
          box.appendChild(badge)
        }
        boxes.appendChild(box)
      }

      if (this.manualFraming && view.selected && view.outer) {
        const outer = document.createElement('div')
        outer.className = 'outer selected'
        outer.style.cssText = `left:${view.outer.left}px;top:${view.outer.top}px;width:${view.outer.width}px;height:${view.outer.height}px;--c:${color}`
        boxes.appendChild(outer)
        for (const edge of ['nw', 'n', 'ne', 'e', 'se', 's', 'sw', 'w']) {
          const handle = document.createElement('div')
          handle.className = 'handle'
          handle.dataset.edge = edge
          handle.dataset.annotationId = view.annotation.id
          handle.style.setProperty('--c', color)
          const position = this.edgePosition(view.outer, edge)
          handle.style.left = `${position.x}px`
          handle.style.top = `${position.y}px`
          handle.addEventListener('pointerdown', (event) => this.startResize(event, view, edge))
          boxes.appendChild(handle)
        }
      }
    }
  }

  private edgePosition(rect: ViewportRect, edge: string): { x: number; y: number } {
    const x = edge.includes('w')
      ? rect.left
      : edge.includes('e')
        ? rect.left + rect.width
        : rect.left + rect.width / 2
    const y = edge.includes('n')
      ? rect.top
      : edge.includes('s')
        ? rect.top + rect.height
        : rect.top + rect.height / 2
    return { x, y }
  }

  private startResize(event: PointerEvent, view: AnnotationView, edge: string): void {
    if (!view.outer) return
    event.preventDefault()
    event.stopPropagation()
    this.resize = {
      id: view.annotation.id,
      edge,
      startX: event.clientX,
      startY: event.clientY,
      outer: view.outer,
      current: view.outer,
    }
    const target = event.currentTarget as HTMLElement
    target.setPointerCapture(event.pointerId)
    target.addEventListener('pointermove', this.onResizeMove)
    target.addEventListener('pointerup', this.onResizeEnd)
    target.addEventListener('pointercancel', this.onResizeEnd)
  }

  private onResizeMove = (event: PointerEvent): void => {
    if (!this.resize) return
    const { edge, startX, startY, outer } = this.resize
    const dx = event.clientX - startX
    const dy = event.clientY - startY
    const next = { ...outer }
    if (edge.includes('w')) {
      next.left = Math.min(outer.left + outer.width - 8, outer.left + dx)
      next.width = outer.width - (next.left - outer.left)
    }
    if (edge.includes('e')) next.width = Math.max(8, outer.width + dx)
    if (edge.includes('n')) {
      next.top = Math.min(outer.top + outer.height - 8, outer.top + dy)
      next.height = outer.height - (next.top - outer.top)
    }
    if (edge.includes('s')) next.height = Math.max(8, outer.height + dy)
    this.resize.current = next
    for (const handle of this.boxes().querySelectorAll<HTMLElement>('.handle')) {
      const pos = this.edgePosition(next, handle.dataset.edge!)
      handle.style.left = `${pos.x}px`
      handle.style.top = `${pos.y}px`
    }
    const outerEl = this.boxes().querySelector('.outer') as HTMLElement | null
    if (outerEl) {
      outerEl.style.left = `${next.left}px`
      outerEl.style.top = `${next.top}px`
      outerEl.style.width = `${next.width}px`
      outerEl.style.height = `${next.height}px`
    }
  }

  private onResizeEnd = (event: PointerEvent): void => {
    if (!this.resize) return
    const { id, current } = this.resize
    this.resize = null
    if (event.type === 'pointercancel') this.renderBoxes()
    else this.callbacks.onResize(id, current)
  }

  private renderList(): void {
    if (!this.state) return
    const state = this.state
    const visible = state.views.filter(
      (view) => !state.filter || view.annotation.author.id === state.filter,
    )
    const rows = visible
      .map((view) => {
        const annotation = view.annotation
        const status = view.live ? annotationLabels[annotation.type] : '历史预览'
        return `<button class="row" data-focus-key="row-${escapeHtml(annotation.id)}" data-annotation="${escapeHtml(annotation.id)}" aria-current="${state.selectedId === annotation.id}">
          <span class="dot" style="background:${annotationAuthorColor(annotation.author.id)}"></span>
          <span class="body"><span class="note">${escapeHtml(annotation.note || annotationLabels[annotation.type])}</span>
          <span class="meta"><span>${escapeHtml(annotation.author.name)}</span><span>${status}</span></span></span>
        </button>`
      })
      .join('')
    this.list().hidden = !this.listOpen
    this.list().innerHTML = `<div class="list-head"><span>标注</span><small>${visible.length} 条${state.filter ? '（已筛选）' : ''}</small></div>
      <div class="rows">${rows || '<div class="empty">当前页面还没有标注。点击标注工具开始。</div>'}</div>`
  }

  private renderHistory(): void {
    this.root.querySelector('.history-preview')?.remove()
    if (!this.state) return
    const view = this.state.views.find(
      (item) =>
        item.annotation.id === this.state?.historyId &&
        item.selected &&
        (!item.live || !!item.annotation.speechUrl),
    )
    if (!view) return
    const annotation = view.annotation
    const shot = annotation.screenshot
    const percent = (value: number) => `${Math.max(0, Math.min(100, value * 100))}%`
    const inner = shot.inner
      ? `<span class="history-inner ${annotation.type === 'point' ? 'history-point' : ''}" style="left:${percent(shot.inner.x)};top:${percent(shot.inner.y)};` +
        `width:${percent(shot.inner.width)};height:${percent(shot.inner.height)}"></span>`
      : ''
    const media = shot.dataUrl
      ? `<div class="history-media" style="aspect-ratio:${shot.width || 16}/${shot.height || 9}">` +
        `<img src="${escapeHtml(shot.dataUrl)}" alt="历史标注截图">${inner}</div>`
      : `<div class="empty">${shot.status === 'pending' ? '截图生成中…' : '历史截图不可用'}</div>`
    const panel = document.createElement('div')
    panel.className = 'history-preview'
    panel.innerHTML = `<div class="history-head"><span>${view.live ? '页面标注' : '历史预览'}</span><button data-history-close data-focus-key="history-close">关闭</button></div>
      ${view.live && !shot.dataUrl ? '' : media}
      <div class="history-meta">
        <span>${escapeHtml(annotation.author.name)}</span>
        ${annotation.speechUrl ? `<a href="${escapeHtml(annotation.speechUrl)}" target="_blank" rel="noopener noreferrer">查看所属${annotation.speechUrl.includes('#comment-') ? '回复' : '帖子'}</a>` : ''}
        <span>${escapeHtml(annotation.target.name || annotationLabels[annotation.type])}</span>
        <span>${escapeHtml(annotation.note || annotationLabels[annotation.type])}</span>
        <span class="${shot.status === 'partial' ? 'warn' : ''}">${
          shot.status === 'partial'
            ? '部分内容未能捕获，截图仅作参考。'
            : view.live
              ? ''
              : shot.dataUrl
                ? '目标已移动或不在当前页面，显示上次截图。'
                : '目标已移动或不在当前页面。'
        }</span>
      </div>`
    panel.querySelector('[data-history-close]')?.addEventListener('click', () => {
      this.callbacks.onSelect(annotation.id)
    })
    this.root.appendChild(panel)
  }

  private applyDock(value: string): void {
    const dock = ['top', 'bottom', 'left', 'right'].includes(value) ? value : 'right'
    this.root.dataset.dock = dock
    const toolbar = this.toolbar()
    toolbar.removeAttribute('style')
    toolbar.setAttribute(
      'aria-orientation',
      ['right', 'left'].includes(dock) ? 'vertical' : 'horizontal',
    )
  }

  private showSettings(): void {
    this.hideComposer()
    if (!this.state) return
    const context = this.state.context
    const rows: [string, string][] = [
      ['页面 key', context?.pageKey || '未提供'],
      ['业务对象', context?.businessObjectKey || '未提供'],
      ['状态 key', context?.stateKey || '未提供'],
      ['存储', this.state.storageStatus === 'saved' ? 'IndexedDB 已保存' : '仅本页暂存'],
      ['截图', window.__GROUPHER_WIDGET_DISABLE_CAPTURE__ ? '已禁用' : '原生 SVG 采集'],
    ]
    const panel = document.createElement('div')
    panel.className = 'popover settings'
    panel.innerHTML = `<div class="list-head"><span>标注设置</span><button data-settings-close>关闭</button></div>
      <label class="settings-row">工具栏位置<select><option value="right">右侧</option><option value="left">左侧</option><option value="top">顶部</option><option value="bottom">底部</option></select></label>
      <label class="settings-row">手动调整截图范围<input type="checkbox" data-framing></label>
      ${rows
        .map(
          ([label, value]) =>
            `<div class="settings-row"><span>${escapeHtml(label)}</span><strong>${escapeHtml(value)}</strong></div>`,
        )
        .join('')}
      <div class="settings-actions"><button data-clear>清除本次标注</button><button data-settings-close>完成</button></div>`
    const framing = panel.querySelector<HTMLInputElement>('[data-framing]')!
    framing.checked = this.manualFraming
    framing.addEventListener('change', () => {
      this.manualFraming = framing.checked
      this.renderBoxes()
      try {
        localStorage.setItem('groupher:annotation-manual-framing', String(framing.checked))
      } catch {
        /* Keep the session preference. */
      }
    })
    const placement = panel.querySelector('select')!
    placement.value = this.root.dataset.dock!
    placement.addEventListener('change', () => {
      this.applyDock(placement.value)
      try {
        localStorage.setItem('groupher:annotation-toolbar-position', placement.value)
      } catch {
        /* Keep the session preference. */
      }
    })
    panel.querySelector('[data-clear]')?.addEventListener('click', () => {
      this.hideComposer()
      this.callbacks.onClear()
    })
    panel.querySelectorAll('[data-settings-close]').forEach((button) => {
      button.addEventListener('click', () => this.closeSettings())
    })
    this.root.appendChild(panel)
    this.composer = panel
    panel.querySelector<HTMLButtonElement>('[data-settings-close]')?.focus({ preventScroll: true })
  }

  closeSettings(): boolean {
    if (!this.composer?.classList.contains('settings')) return false
    this.hideComposer()
    this.focusControl('settings')
    return true
  }

  private onToolbarPointerDown = (event: PointerEvent): void => {
    if (event.button !== 0 || (event.target as Element).closest('button')) return
    const toolbar = this.toolbar()
    const rect = toolbar.getBoundingClientRect()
    toolbar.style.left = `${rect.left}px`
    toolbar.style.top = `${rect.top}px`
    toolbar.style.right = 'auto'
    toolbar.style.bottom = 'auto'
    toolbar.style.transform = 'none'
    this.toolbarDrag = {
      pointerId: event.pointerId,
      startX: event.clientX,
      startY: event.clientY,
      left: rect.left,
      top: rect.top,
      moved: false,
    }
    this.suppressToolbarClick = false
    toolbar.setPointerCapture(event.pointerId)
    event.preventDefault()
  }

  private onToolbarPointerMove = (event: PointerEvent): void => {
    const drag = this.toolbarDrag
    if (!drag || drag.pointerId !== event.pointerId) return
    const dx = event.clientX - drag.startX
    const dy = event.clientY - drag.startY
    if (Math.abs(dx) > 3 || Math.abs(dy) > 3) drag.moved = true
    const toolbar = this.toolbar()
    const rect = toolbar.getBoundingClientRect()
    const left = Math.max(8, Math.min(drag.left + dx, window.innerWidth - rect.width - 8))
    const top = Math.max(8, Math.min(drag.top + dy, window.innerHeight - rect.height - 8))
    toolbar.style.left = `${left}px`
    toolbar.style.top = `${top}px`
    this.suppressToolbarClick = drag.moved
  }

  private endToolbarDrag = (event: PointerEvent): void => {
    if (!this.toolbarDrag || this.toolbarDrag.pointerId !== event.pointerId) return
    this.toolbar().releasePointerCapture(event.pointerId)
    this.toolbarDrag = null
  }

  private onToolbarClick = (event: Event): void => {
    if (this.suppressToolbarClick) {
      this.suppressToolbarClick = false
      return
    }
    const target = (event.target as Element).closest('button')
    if (!target) return
    const action = target.getAttribute('data-action')
    const tool = target.getAttribute('data-tool') as AnnotationType | null
    const author = target.getAttribute('data-author')
    if (action === 'list') {
      this.listOpen = !this.listOpen
      this.renderToolbar()
      this.renderList()
      const firstRow = this.listOpen && this.list().querySelector<HTMLButtonElement>('button.row')
      if (firstRow) firstRow.focus({ preventScroll: true })
      else this.focusControl('list')
    } else if (tool) this.callbacks.onTool()
    else if (action === 'back') this.callbacks.onBack()
    else if (action === 'close') this.callbacks.onClose()
    else if (action === 'visibility') this.callbacks.onVisibility()
    else if (action === 'clear') this.callbacks.onClear()
    else if (action === 'settings') this.showSettings()
    else if (author) this.callbacks.onFilter(author)
  }

  private onListClick = (event: Event): void => {
    const target = (event.target as Element).closest('[data-annotation]')
    const id = target?.getAttribute('data-annotation')
    if (id) this.callbacks.onSelect(id)
  }

  showComposer(options: ComposerOptions): void {
    this.hideComposer()
    const popover = document.createElement('div')
    popover.className = 'popover comment-input'
    popover.innerHTML = `<textarea rows="1" maxlength="500" placeholder="添加评论…" aria-label="标注短评"></textarea>
      <button class="save" data-save aria-label="保存标注" title="保存标注"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"><path d="M12 19V5m-7 7 7-7 7 7"/></svg></button>`
    const textarea = popover.querySelector('textarea') as HTMLTextAreaElement
    if (options.onDelete) {
      popover.classList.add('editing')
      popover.querySelector('[data-save]')!.outerHTML =
        `<div class="edit-actions"><button data-delete aria-label="删除标注" title="删除标注"><svg viewBox="2 0 24 24" fill="none" stroke="currentColor" stroke-width="1.7"><path d="M3 6h18M9 6V3h6v3M6 6l1 15h10l1-15M10 10v7m4-7v7"/></svg></button><button data-cancel>取消</button><button class="save" data-save>保存</button></div>`
      popover.querySelector('[data-delete]')!.addEventListener('click', options.onDelete)
      popover.querySelector('[data-cancel]')!.addEventListener('click', options.onDismiss)
    }
    textarea.value = options.note
    this.root.appendChild(popover)
    const requireComment = () => {
      textarea.focus({ preventScroll: true })
      textarea.setAttribute('aria-invalid', 'true')
      if (!window.matchMedia('(prefers-reduced-motion: reduce)').matches) {
        popover.animate(
          [0, -4, 4, -3, 3, 0].map((x) => ({ transform: `translateX(${x}px)` })),
          220,
        )
      }
    }
    const fitComment = () => {
      popover.classList.remove('multiline')
      textarea.style.height = '0px'
      if (
        !options.onDelete &&
        textarea.scrollHeight > parseFloat(getComputedStyle(textarea).lineHeight)
      ) {
        popover.classList.add('multiline')
      }
      textarea.style.height = textarea.scrollHeight + 'px'
      this.positionComment(options.rect)
    }
    textarea.addEventListener('input', () => {
      textarea.removeAttribute('aria-invalid')
      fitComment()
    })
    this.composerEvents = new AbortController()
    let outsidePress = false
    const guardOutside = (event: Event) => {
      if (event.type === 'pointerdown') outsidePress = false
      const path = event.composedPath()
      if (
        path.includes(popover) ||
        path.some(
          (node) =>
            node instanceof Element &&
            node.getRootNode() === this.shadow &&
            node.classList.contains('handle'),
        )
      )
        return
      event.preventDefault()
      event.stopImmediatePropagation()
      if (event.type === 'pointerdown') outsidePress = true
      if (event.type === 'click' && outsidePress) options.onDismiss()
    }
    for (const type of ['pointerdown', 'mousedown', 'pointerup', 'mouseup', 'click']) {
      window.addEventListener(type, guardOutside, {
        capture: true,
        signal: this.composerEvents.signal,
      })
    }
    popover.querySelector('[data-save]')?.addEventListener('click', () => {
      const note = textarea.value.trim()
      if (!note) {
        requireComment()
        return
      }
      this.hideComposer()
      options.onSave(note)
    })
    textarea.addEventListener('keydown', (event) => {
      if (event.key === 'Enter' && !event.isComposing && !event.shiftKey) {
        event.preventDefault()
        popover.querySelector<HTMLButtonElement>('[data-save]')?.click()
      }
    })
    this.composer = popover
    fitComment()
    textarea.focus({ preventScroll: true })
  }

  private positionComment(fallback?: ViewportRect): void {
    const input = this.composer
    if (!input?.classList.contains('comment-input')) return
    const anchor = this.boxes().querySelector('.active .badge')?.getBoundingClientRect()
    const rect = fallback ?? this.state?.views.find((view) => view.selected)?.rects[0]
    if (!anchor && !rect) return
    const x = anchor ? anchor.left + anchor.width / 2 : rect!.left + rect!.width
    const y = anchor?.bottom ?? rect!.top
    const { width, height } = input.getBoundingClientRect()
    const above = (anchor?.top ?? y - 25) - height - 8
    input.style.left = `${Math.max(8, Math.min(x - width / 2, window.innerWidth - width - 8))}px`
    const outer = this.boxes().querySelector('.outer')?.getBoundingClientRect()
    let top = y + height + 16 <= window.innerHeight ? y + 8 : above
    if (outer) {
      if (above >= 8) top = above
      else if (outer.bottom + height + 16 <= window.innerHeight) top = outer.bottom + 8
      else if (outer.right + width + 16 <= window.innerWidth)
        input.style.left = `${outer.right + 8}px`
    }
    input.style.top = `${Math.max(8, Math.min(top, window.innerHeight - height - 8))}px`
  }

  get hasComposer(): boolean {
    return this.composer !== null
  }

  hideComposer(): void {
    this.composerEvents?.abort()
    this.composer?.remove()
    this.composer = null
  }

  setSelection(rect: ViewportRect | null): void {
    const element = this.selection()
    if (!rect) {
      element.style.display = 'none'
      return
    }
    element.style.display = 'block'
    element.style.left = `${rect.left}px`
    element.style.top = `${rect.top}px`
    element.style.width = `${rect.width}px`
    element.style.height = `${rect.height}px`
  }

  toast(message: string, action?: { label: string; run: () => void }): void {
    if (this.toastTimer !== undefined) window.clearTimeout(this.toastTimer)
    const slot = this.root.querySelector('.toast-slot') as HTMLElement
    slot.innerHTML = ''
    const toast = document.createElement('div')
    toast.className = 'toast'
    toast.innerHTML = `<span>${escapeHtml(message)}</span>`
    if (action) {
      const button = document.createElement('button')
      button.textContent = action.label
      button.addEventListener('click', () => {
        toast.remove()
        action.run()
      })
      toast.appendChild(button)
    }
    slot.appendChild(toast)
    this.toastTimer = window.setTimeout(() => toast.remove(), 6000)
  }
}

/** 为当前文档内的新标注生成标识。 */
export function nextAnnotationId(): string {
  sequence += 1
  return `ann_${Date.now().toString(36)}_${sequence.toString(36)}`
}
