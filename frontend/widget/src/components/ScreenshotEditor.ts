import { html, nothing } from 'lit'

import type { DraftStore } from '../annotations/storage'
import type { Annotation } from '../annotations/types'
import { icon } from './icons'
import { renderScreenshot } from './Screenshot'

export class ScreenshotEditor {
  private masking = false
  private maskStart?: { x: number; y: number; pointerId: number }
  private validationError = ''

  constructor(
    private store: DraftStore,
    private requestUpdate: () => void,
  ) {}

  private maskPointer(event: PointerEvent, item: Annotation): void {
    if (!this.masking || !event.isPrimary) return
    const image = event.currentTarget as HTMLImageElement
    const rect = image.getBoundingClientRect()
    if (!rect.width || !rect.height || !image.naturalWidth) return
    const x =
      Math.max(0, Math.min(1, (event.clientX - rect.left) / rect.width)) * image.naturalWidth
    const y =
      Math.max(0, Math.min(1, (event.clientY - rect.top) / rect.height)) * image.naturalHeight
    if (event.type === 'pointerdown') {
      if (event.button !== 0) return
      event.preventDefault()
      image.setPointerCapture(event.pointerId)
      this.maskStart = { x, y, pointerId: event.pointerId }
      return
    }
    const start = this.maskStart
    this.maskStart = undefined
    if (!start || start.pointerId !== event.pointerId || event.type !== 'pointerup') return
    const canvas = document.createElement('canvas')
    canvas.width = image.naturalWidth
    canvas.height = image.naturalHeight
    const ctx = canvas.getContext('2d')
    if (!ctx) return
    const left = Math.floor(Math.min(start.x, x))
    const top = Math.floor(Math.min(start.y, y))
    ctx.drawImage(image, 0, 0)
    ctx.fillStyle = '#000'
    ctx.fillRect(
      left,
      top,
      Math.ceil(Math.max(start.x, x)) - left,
      Math.ceil(Math.max(start.y, y)) - top,
    )
    const dataUrl = canvas.toDataURL('image/png')
    const annotations = this.store.draft.annotations.map((annotation) =>
      annotation === item ? { ...item, screenshot: { ...item.screenshot, dataUrl } } : annotation,
    )
    if (!this.store.fitsDraft({ annotations })) {
      this.validationError = '草稿容量上限为 30 MiB，请先移除附件再遮盖截图。'
      this.requestUpdate()
      return
    }
    item.screenshot.dataUrl = dataUrl
    this.masking = false
    this.store.touch()
    this.requestUpdate()
  }

  render(item: Annotation, index: number, close: () => void) {
    return html`<div class="preview-card screenshot-preview">
      <div class="preview-head">
        <strong>标注截图</strong
        ><button
          class="shot-close"
          aria-label="关闭截图"
          title="关闭截图"
          data-close-shot
          @click=${close}
        >
          ${icon('close')}
        </button>
      </div>
      ${renderScreenshot(item, index, this.masking ? (event) => this.maskPointer(event, item) : undefined)}
      ${this.validationError ? html`<p role="alert">${this.validationError}</p>` : nothing}
      ${
        item.screenshot.dataUrl
          ? html`<div class="preview-actions">
              <button
                class="publish-post"
                aria-pressed=${this.masking}
                @click=${() => {
                  this.masking = !this.masking
                  this.maskStart = undefined
                  this.requestUpdate()
                }}
              >
                ${this.masking ? '取消遮盖' : '遮盖截图区域'}
              </button>
              <button
                class="publish-post"
                @click=${() => {
                  item.screenshot = { status: 'removed' }
                  this.masking = false
                  this.store.touch()
                  this.requestUpdate()
                }}
              >
                移除截图
              </button>
            </div>`
          : nothing
      }
      ${
        item.screenshot.status === 'failed'
          ? html`<button
              class="publish-post"
              @click=${() => {
                item.screenshot = { status: 'removed' }
                this.store.touch()
                this.requestUpdate()
              }}
            >
              确认无图发布
            </button>`
          : nothing
      }
      ${this.masking ? html`<p role="status">在图片上拖动以遮盖该区域。</p>` : nothing}
      <p class="preview-body">${item.note}</p>
    </div>`
  }
}
