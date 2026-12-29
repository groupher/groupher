import { LitElement, html, nothing, unsafeCSS } from 'lit'

import { DraftStore } from '../annotations/storage'
import { annotationLabels } from '../annotations/types'
import type { Annotation, DraftAttachment, DraftTarget } from '../annotations/types'
import { bootstrap, readView } from '../api/client'
import { VIEWS, type WidgetBootstrap, type WidgetContent, type WidgetView } from '../api/contract'
import { publicLink, renderContent } from '../components/ContentList'
import { widgetCopy } from '../components/copy'
import { icon } from '../components/icons'
import { renderPostComposerOptions } from '../components/PostComposerOptions'
import { renderScreenshot } from '../components/Screenshot'
import type { WidgetPageContext } from '../loader/install'

import widgetStyles from '../salon/panel.css?inline'

export const GROUPHER_WIDGET_TAG = 'groupher-widget'

type Controller = import('../annotations/controller').AnnotationController

function isAnnotation(value: unknown): value is Annotation {
  if (!value || typeof value !== 'object') return false
  const item = value as Partial<Annotation>
  return (
    typeof item.id === 'string' &&
    (item.type === 'point' ||
      item.type === 'element' ||
      item.type === 'region' ||
      item.type === 'text') &&
    !!item.identity &&
    typeof item.identity.pageKey === 'string' &&
    typeof item.identity.origin === 'string'
  )
}

function formatBytes(size: number): string {
  if (size < 1024) return `${size} B`
  if (size < 1024 * 1024) return `${(size / 1024).toFixed(1)} KB`
  return `${(size / 1024 / 1024).toFixed(1)} MB`
}

export class GroupherWidgetElement extends LitElement {
  static styles = unsafeCSS(widgetStyles)

  endpoint!: URL
  wallpaper = 'amber-mauve'
  private current?: WidgetView
  private installation?: WidgetBootstrap
  private cache = new Map<WidgetView, WidgetContent>()
  private loading = new Set<WidgetView | 'bootstrap'>()
  private failed = new Set<WidgetView | 'bootstrap'>()
  private position = new Map<WidgetView, number>()
  private requests = new AbortController()
  private failedLogo?: string
  private expanded = false
  private opened = false
  private panelAnimation?: Animation
  private trigger?: HTMLElement
  private viewport = window.matchMedia('(max-width: 520px)')
  private overflow?: string

  private pageContext: WidgetPageContext | null = null
  private restoringDraft?: Promise<void>
  private draftReady = false
  private store?: DraftStore
  private unsubscribe?: () => void
  private annotations?: Controller
  private annotationLoading = false
  private samples: Annotation[] = []
  private screenshotId?: string
  private screenshotEditor?: import('../components/ScreenshotEditor').ScreenshotEditor
  private body = ''
  private attachments: DraftAttachment[] = []
  private previewRenderer?: typeof import('../components/PostPreview').renderPostPreview
  private previewing = false
  private publishing = false
  private publishStatus = ''
  private validationError = ''

  private get dialog() {
    return this.renderRoot.querySelector('dialog')!
  }
  private get scroller() {
    return this.renderRoot.querySelector<HTMLElement>('[role="tabpanel"]')
  }

  connectedCallback() {
    super.connectedCallback()
    this.viewport.addEventListener('change', this.resize)
    window.addEventListener('pagehide', this.flushDraft)
    const widgetId = this.endpoint?.searchParams.get('widgetId') ?? 'w_unknown'
    this.draftReady = false
    this.store = new DraftStore(widgetId)
    this.unsubscribe = this.store.subscribe(this.syncDraft)
    const samples = window.__GROUPHER_ANNOTATION_SAMPLES__
    if (Array.isArray(samples)) this.samples = samples.filter(isAnnotation)
    this.restoringDraft = this.restoreDraft()
  }

  disconnectedCallback() {
    this.viewport.removeEventListener('change', this.resize)
    window.removeEventListener('pagehide', this.flushDraft)
    this.requests.abort()
    this.panelAnimation?.cancel()
    for (const url of this.imageUrls.values()) URL.revokeObjectURL(url)
    this.imageUrls.clear()
    this.unsubscribe?.()
    this.unsubscribe = undefined
    void this.annotations?.destroy()
    this.annotations = undefined
    void this.store?.flush()
    this.finishClose()
    super.disconnectedCallback()
  }

  /** Called by the loader, both at first click and on every host update. */
  setPageContext(context: WidgetPageContext | null): void {
    this.pageContext = context
    this.annotations?.setPageContext(context)
    this.requestUpdate()
  }

  private flushDraft = (): void => {
    this.store?.flushOnPageHide()
  }

  private syncDraft = (): void => {
    const draft = this.store?.draft
    if (!draft) return
    this.body = draft.body
    this.attachments = draft.attachments
    this.requestUpdate()
  }

  private async restoreDraft(): Promise<void> {
    const store = this.store
    if (!store) return
    const { postingPartition } = await import('../api/posting-session')
    const partition = await postingPartition(this.endpoint).catch(() => undefined)
    if (!this.isConnected || store !== this.store) return
    await store.restore({ type: 'post', key: 'post:new', label: '新帖' }, partition)
    if (!this.isConnected || store !== this.store) return
    this.draftReady = true
    this.syncDraft()
  }

  private resize = () => {
    if (this.opened) this.present()
    this.requestUpdate()
  }

  private present() {
    const dialog = this.dialog
    if (dialog.open) dialog.close()
    if (this.viewport.matches) {
      dialog.showModal()
      this.overflow ??= document.documentElement.style.overflow
      document.documentElement.style.overflow = 'hidden'
    } else {
      this.unlockScroll()
      dialog.show()
    }
    dialog.querySelector<HTMLElement>('[data-close]')?.focus({ preventScroll: true })
  }

  private unlockScroll() {
    if (this.overflow === undefined) return
    document.documentElement.style.overflow = this.overflow
    this.overflow = undefined
  }

  async togglePanel(trigger: HTMLElement) {
    if (this.opened) {
      this.closePanel()
      return
    }
    this.opened = true
    this.trigger = trigger
    this.trigger.setAttribute('aria-expanded', 'true')
    this.requestUpdate()
    await this.updateComplete
    if (!this.isConnected || !this.opened) return
    if (!this.dialog.open) this.present()
    this.animatePanel(true)
    if (!this.installation) void this.load()
  }

  private closePanel = () => {
    if (!this.opened) return
    this.opened = false
    const animation = this.animatePanel(false)
    if (animation) {
      void animation.finished.then(
        () => this.finishClose(),
        () => {},
      )
    } else {
      this.finishClose()
    }
  }

  private animatePanel(open: boolean) {
    this.panelAnimation?.cancel()
    if (
      !this.dialog.open ||
      !this.dialog.animate ||
      window.matchMedia('(prefers-reduced-motion: reduce)').matches
    )
      return
    const rest = { opacity: 1, transform: 'none' }
    const off = { opacity: 0, transform: 'translateY(10px) scale(.98)' }
    this.panelAnimation = this.dialog.animate(open ? [off, rest] : [rest, off], {
      duration: open ? 200 : 140,
      easing: open ? 'cubic-bezier(.2,.75,.25,1)' : 'ease-in',
      fill: open ? 'none' : 'forwards',
    })
    return this.panelAnimation
  }

  private finishClose() {
    this.opened = false
    this.renderRoot.querySelector('dialog')?.close()
    this.unlockScroll()
    this.trigger?.setAttribute('aria-expanded', 'false')
    this.trigger?.focus({ preventScroll: true })
  }

  private async load(view?: WidgetView) {
    const key = view ?? 'bootstrap'
    if (this.loading.has(key) || (view && this.cache.has(view))) return
    this.loading.add(key)
    this.failed.delete(key)
    this.requestUpdate()
    const signal = this.requests.signal
    try {
      if (view) {
        const data = await readView(this.endpoint, view, signal)
        if (!signal.aborted) this.cache.set(view, data)
      } else {
        const data = await bootstrap(this.endpoint, signal)
        if (signal.aborted) return
        this.installation = data
        this.current = data.content?.view ?? VIEWS.find((view) => data.views.includes(view))
        if (data.content) this.cache.set(data.content.view, data.content)
      }
    } catch {
      if (!signal.aborted) this.failed.add(key)
    } finally {
      this.loading.delete(key)
      if (!signal.aborted) this.requestUpdate()
    }
  }

  private async select(view: WidgetView) {
    if (this.current === view) return
    if (this.current) this.position.set(this.current, this.scroller?.scrollTop ?? 0)
    this.current = view
    this.requestUpdate()
    void this.load(view)
    await this.updateComplete
    if (this.current === view && this.scroller)
      this.scroller.scrollTop = this.position.get(view) ?? 0
  }

  private navigateTabs(event: KeyboardEvent, view: WidgetView, views: WidgetView[]) {
    const index = views.indexOf(view)
    let next: WidgetView
    switch (event.key) {
      case 'ArrowLeft':
        next = views[(index + views.length - 1) % views.length]
        break
      case 'ArrowRight':
        next = views[(index + 1) % views.length]
        break
      case 'Home':
        next = views[0]
        break
      case 'End':
        next = views[views.length - 1]
        break
      default:
        return
    }
    event.preventDefault()
    this.renderRoot.querySelector<HTMLElement>(`#tab-${next}`)?.focus()
    void this.select(next)
  }

  private renderContent() {
    const copy = widgetCopy()
    const key = this.current ?? 'bootstrap'
    if (this.failed.has(key))
      return html`<div role="alert" class="notice">
        ${copy.unavailable}<button class="retry" @click=${() => this.load(this.current)}>
          ${copy.retry}
        </button>
      </div>`
    if (!this.installation || this.loading.has(key))
      return html`<p role="status" class="notice">${copy.loading}</p>`
    const content = this.current && this.cache.get(this.current)
    return content
      ? renderContent(content, (item) => {
          if (item.innerId)
            void this.openComposer({
              type: 'comment',
              key: `comment:${item.innerId}`,
              label: item.title,
            })
        })
      : html`<p class="notice">${copy.noViews}</p>`
  }

  private async openComposer(target: DraftTarget) {
    if (!this.store || this.publishing) return
    await this.store.flush()
    if (this.store.target.key !== target.key && this.samples.some((item) => item.speechUrl))
      this.samples = []
    await this.store.open(target)
    this.previewing = false
    this.screenshotId = ''
    this.publishStatus = ''
    this.validationError = ''
    this.requestUpdate()
    await this.updateComplete
    this.renderRoot.querySelector<HTMLTextAreaElement>('[data-body]')?.focus()
  }

  private clearPostingIdentity = async (): Promise<void> => {
    if (!this.store?.postingPartition || this.publishing) return
    const partition = this.store.postingPartition
    this.publishing = true
    this.requestUpdate()
    try {
      await this.store.flush()
      const { revokePostingAccess } = await import('../api/posting-session')
      await revokePostingAccess(this.endpoint, partition)
      await this.store.restore({ type: 'post', key: 'post:new', label: '新帖' })
      this.screenshotId = undefined
      this.previewing = false
      this.validationError = ''
      this.publishStatus = '匿名投稿身份已清除。'
    } catch {
      this.publishStatus = '清除未确认，请重试。'
    } finally {
      this.publishing = false
      this.requestUpdate()
    }
  }

  private async ensureController(): Promise<Controller | null> {
    if (this.annotations) return this.annotations
    if (!this.pageContext?.pageKey) {
      this.validationError = '当前页面缺少 pageKey，暂时不能建立页面身份。'
      this.requestUpdate()
      return null
    }
    const { AnnotationController } = await import('../annotations/controller')
    this.annotations = new AnnotationController({
      store: this.store!,
      getContext: () => this.pageContext,
      getPublished: () => this.samples,
      loadScreenshot: async (ref) => {
        const { resolveScreenshot } = await import('../api/resolve-annotation')
        return resolveScreenshot(this.endpoint, ref, this.requests.signal)
      },
      collapse: () => {
        if (this.opened) this.finishClose()
      },
      reopen: async () => {
        if (!this.trigger) return
        await this.togglePanel(this.trigger)
        this.renderRoot
          .querySelector<HTMLButtonElement>('[data-annotate]')
          ?.focus({ preventScroll: true })
      },
      onChange: this.syncDraft,
      onDelete: this.removeAnnotation,
    })
    this.annotations.setPageContext(this.pageContext)
    return this.annotations
  }

  async locate(trigger: HTMLElement, ref: string | number): Promise<void> {
    if (!this.opened) this.trigger = trigger
    try {
      const { resolveAnnotation } = await import('../api/resolve-annotation')
      const [discussion] = await Promise.all([
        resolveAnnotation(this.endpoint, ref, this.requests.signal),
        this.restoringDraft,
      ])
      if (!this.isConnected) return
      const controller = await this.ensureController()
      if (!controller) throw new Error()
      if (Number(this.store?.target.key.split(':')[1]) !== discussion.root) {
        await this.openComposer({
          type: 'comment',
          key: `comment:${discussion.root}`,
          label: '回复帖子',
        })
      }
      this.samples = discussion.annotations
      if (discussion.selected) controller.locate(discussion.selected)
      else controller.showList()
    } catch {
      if (!this.isConnected) return
      this.samples = []
      this.annotations?.close()
      this.validationError = '无法在当前页面定位标注，请返回社区查看。'
      if (!this.opened) await this.togglePanel(trigger)
      this.requestUpdate()
    }
  }

  private startAnnotating = async (): Promise<void> => {
    if (this.annotationLoading) return
    this.annotationLoading = true
    this.validationError = ''
    this.requestUpdate()
    try {
      const controller = await this.ensureController()
      controller?.startMarking()
    } catch (error) {
      this.validationError = error instanceof Error ? error.message : '标注工具加载失败，请重试。'
    } finally {
      this.annotationLoading = false
      this.requestUpdate()
    }
  }

  private async showScreenshot(id?: string): Promise<void> {
    if (id && this.store?.draft.pendingPost) return
    const previous = this.screenshotId
    this.screenshotId = id
    this.screenshotEditor = undefined
    if (id && this.store) {
      try {
        const { ScreenshotEditor } = await import('../components/ScreenshotEditor')
        if (this.screenshotId !== id || !this.isConnected) return
        this.screenshotEditor = new ScreenshotEditor(this.store, () => this.requestUpdate())
      } catch {
        this.screenshotId = undefined
        this.validationError = '截图编辑器未能加载，请重试。'
      }
    }
    this.requestUpdate()
    void this.updateComplete.then(() => {
      const selector = id
        ? '[data-close-shot]'
        : `[data-annotation-id="${CSS.escape(previous ?? '')}"] .draft-open`
      this.renderRoot.querySelector<HTMLButtonElement>(selector)?.focus({ preventScroll: true })
    })
  }

  private removeAnnotation = (id: string): void => {
    const draft = this.store?.draft
    if (!draft) return
    draft.annotations = draft.annotations.filter((annotation) => annotation.id !== id)
    this.store?.touch()
    this.syncDraft()
  }

  private postTitle(body: string): string {
    if (this.store?.target.type === 'comment') return ''
    const text = body.trim().replace(/\s+/gu, ' ')
    let title = ''
    let count = 0
    for (const { segment } of new Intl.Segmenter(undefined, { granularity: 'grapheme' }).segment(
      text,
    )) {
      title += segment
      if (++count === 15) break
    }
    return title
  }

  private onBodyInput = (event: Event): void => {
    const input = event.target as HTMLTextAreaElement
    const value = input.value
    const title = this.postTitle(value)
    if (this.store && !this.store.fitsDraft({ body: value, title })) {
      input.value = this.body
      this.validationError = '草稿容量上限为 30 MiB，请移除附件后继续编辑。'
      this.requestUpdate()
      return
    }
    this.body = value
    if (this.store) {
      this.store.draft.body = value
      this.store.draft.title = title
      this.store.touch()
    }
    if (this.validationError) this.validationError = ''
  }

  private pickFiles = (): void => {
    this.renderRoot.querySelector<HTMLInputElement>('[data-files]')?.click()
  }

  private onFiles = (event: Event): void => {
    const input = event.target as HTMLInputElement
    try {
      if (input.files?.length) this.store?.addAttachments(input.files)
      this.validationError = ''
    } catch (error) {
      this.validationError = error instanceof Error ? error.message : '无法添加附件。'
    }
    input.value = ''
    this.syncDraft()
  }

  private removeAttachment = (id: string): void => {
    this.store?.removeAttachment(id)
    this.syncDraft()
  }

  private validate(): string | null {
    const draft = this.store?.draft
    if (!draft) return '草稿尚未就绪。'
    if (!draft.body.trim()) {
      return draft.target.type === 'post' ? '请填写帖子正文。' : '请填写回复正文。'
    }
    return null
  }

  private preview = (): void => {
    const error = this.validate()
    if (error) {
      this.validationError = error
      this.store?.touch()
      this.requestUpdate()
      void this.updateComplete.then(() =>
        this.renderRoot.querySelector<HTMLTextAreaElement>('[data-body]')?.focus(),
      )
      return
    }
    this.validationError = ''
    this.publishStatus = ''
    this.setPreview(true)
  }

  private async setPreview(open: boolean): Promise<void> {
    this.previewing = open
    if (open && !this.previewRenderer) {
      try {
        this.previewRenderer = (await import('../components/PostPreview')).renderPostPreview
      } catch {
        this.previewing = false
        this.validationError = '预览加载失败，请重试。'
      }
    }
    this.requestUpdate()
    await this.updateComplete
    this.renderRoot
      .querySelector<HTMLButtonElement>(open ? '.preview-back' : '.preview.send')
      ?.focus({ preventScroll: true })
  }

  private publish = async (): Promise<void> => {
    const store = this.store
    if (this.publishing || !store) return
    this.publishing = true
    this.publishStatus = ''
    this.requestUpdate()
    try {
      const { sendPost } = await import('../api/send-post')
      await sendPost(this.endpoint, store)
      this.previewing = false
      this.publishStatus = store.target.type === 'comment' ? '回复已提交。' : '帖子已提交。'
    } catch (error) {
      this.publishStatus = error instanceof Error ? error.message : '发送失败，请重试。'
    } finally {
      this.publishing = false
      this.requestUpdate()
    }
  }

  private imageUrls = new Map<string, string>()

  private renderDraftCards(editable: boolean) {
    const draft = this.store?.draft
    for (const [id, url] of this.imageUrls) {
      if (!draft?.attachments.some((file) => file.id === id)) {
        URL.revokeObjectURL(url)
        this.imageUrls.delete(id)
      }
    }
    if (!draft || !(draft.annotations.length || draft.attachments.length)) return nothing
    return html`<div class="draft-items gap-1" aria-label="标注和附件">
      ${draft.annotations.map(
        (item, index) =>
          html`<div
            class="draft-item h-16 w-20 flex-none rounded-md p-0.5"
            data-annotation-id=${item.id}
          >
            <div class="draft-thumb rounded-sm">${renderScreenshot(item, index)}</div>
            <button
              class="draft-open"
              ?disabled=${this.publishing || !!draft.pendingPost}
              aria-label=${'查看截图：' + (item.note || annotationLabels[item.type])}
              @click=${() => this.showScreenshot(item.id)}
            ></button>
            ${
              editable
                ? html`<button
                    class="draft-remove top-0 right-0 grid size-3.5 translate-x-1/3 -translate-y-1/3 place-items-center"
                    aria-label="移除"
                    title="移除标注"
                    @click=${() => this.removeAnnotation(item.id)}
                  >
                    ${icon('close')}
                  </button>`
                : nothing
            }
          </div>`,
      )}
      ${draft.attachments.map((file) => {
        let url = this.imageUrls.get(file.id)
        if (!url && file.type.startsWith('image/') && file.blob) {
          url = URL.createObjectURL(file.blob)
          this.imageUrls.set(file.id, url)
        }
        return html`<div class="draft-item h-16 w-20 flex-none rounded-md p-0.5" title=${file.name}>
          ${
            url
              ? html`<div class="draft-thumb rounded-sm"><img src=${url} alt="" /></div>
                  <span class="draft-caption">${file.name}</span>`
              : html`<strong class="file-name">${file.name}</strong
                  ><small>${formatBytes(file.size)}</small
                  ><span class="draft-caption">${file.name.split('.').pop()?.toUpperCase()}</span>`
          }
          ${editable ? html`<button class="draft-remove top-0 right-0 grid size-3.5 translate-x-1/3 -translate-y-1/3 place-items-center" aria-label="移除" title="移除附件" @click=${() => this.removeAttachment(file.id)}>${icon('close')}</button>` : nothing}
        </div>`
      })}
    </div>`
  }

  private renderComposer() {
    const locked = this.publishing || !!this.store?.draft.pendingPost
    if (!this.draftReady) return html`<p role="status">正在恢复草稿…</p>`
    const items = this.store?.draft.annotations ?? []
    const index = items.findIndex((item) => item.id === this.screenshotId)
    if (index >= 0 && this.screenshotEditor) {
      return this.screenshotEditor.render(items[index], index, () => this.showScreenshot())
    }
    if (this.previewing && this.previewRenderer && this.store) {
      return this.previewRenderer(
        this.store,
        this.renderDraftCards(false),
        this.publishing,
        this.publishStatus,
        () => this.setPreview(false),
        this.publish,
      )
    }

    const target = this.store?.target
    return html` ${
        target?.type === 'comment'
          ? html`<div>
              回复：${target.label}
              <button
                @click=${(event: Event) => this.locate(event.currentTarget as HTMLElement, Number(target.key.split(':')[1]))}
              >
                查看页面标注
              </button>
              <button
                @click=${() => this.openComposer({ type: 'post', key: 'post:new', label: '新帖' })}
              >
                返回发帖
              </button>
            </div>`
          : nothing
      }
      <div class="composer">
        ${this.store?.target.type === 'post' ? renderPostComposerOptions(this.store) : nothing}
        <div class="composer-input">
          ${this.publishStatus ? html`<p role="status">${this.publishStatus}</p>` : nothing}
          ${this.store?.postingPartition && !this.store.postingPartition.startsWith('user:') ? html`<button ?disabled=${this.publishing} @click=${this.clearPostingIdentity}>清除匿名投稿身份</button>` : nothing}
          ${locked ? html`<p role="status">待确认，重试将发送原内容。</p>` : nothing}
          <textarea
            data-body
            ?readonly=${locked}
            aria-label="反馈内容"
            placeholder=${this.store?.target.type === 'comment' ? '填写回复正文' : '你希望这里增加什么功能？'}
            aria-invalid=${String(Boolean(this.validationError))}
            .value=${this.body}
            @input=${this.onBodyInput}
          ></textarea>
          ${
            this.validationError
              ? html`<p class="composer-error" role="alert">${this.validationError}</p>`
              : nothing
          }
          ${
            this.store?.storageStatus === 'temporary'
              ? html`<p class="storage-note" role="status">
                  仅本页暂存：当前浏览器无法写入本地存储，刷新会丢失草稿。
                </p>`
              : nothing
          }
          <div class="composer-toolbar">
            <button
              ?disabled=${locked}
              title="添加附件"
              aria-label="添加附件"
              @click=${this.pickFiles}
            >
              ${icon('attach')}
            </button>
            <button
              data-annotate
              title="标注页面"
              aria-label="标注页面"
              ?disabled=${locked || this.annotationLoading}
              @click=${() => void this.startAnnotating()}
            >
              ${icon('annotate')}
            </button>
            <button
              class="preview send"
              aria-label="预览反馈"
              title="预览反馈"
              @click=${this.preview}
            >
              ${icon('send')}
            </button>
          </div>
          <input
            data-files
            ?disabled=${locked}
            class="visually-hidden"
            type="file"
            multiple
            aria-label="选择附件"
            @change=${this.onFiles}
          />
        </div>
        ${this.renderDraftCards(!locked)}
      </div>`
  }

  protected render() {
    const copy = widgetCopy()
    const title = this.installation?.community.title || copy.open
    const logo = publicLink(this.installation?.community.logo ?? null)
    const asset =
      this.wallpaper === 'amber-mauve' ? 'amber-mauve-phone.webp' : `${this.wallpaper}.svg`
    const wallpaper =
      this.wallpaper === 'none'
        ? 'none'
        : `url("${new URL('/landing/wallpaper/' + asset, this.endpoint)}")`
    const composingPost =
      this.current === 'post' &&
      this.store?.target.type === 'post' &&
      !this.previewing &&
      !this.screenshotId
    const views = VIEWS.filter((view) => this.installation?.views.includes(view))
    return html`
      <dialog
        class=${this.expanded ? 'wide' : ''}
        style=${`--widget-wallpaper: ${wallpaper}`}
        aria-labelledby="community-name"
        aria-modal=${String(this.viewport.matches)}
        @cancel=${(event: Event) => {
          event.preventDefault()
          if (this.screenshotId) this.showScreenshot()
          else this.closePanel()
        }}
        @keydown=${(event: KeyboardEvent) => {
          if (event.key === 'Escape') {
            event.preventDefault()
            event.stopPropagation()
            if (this.screenshotId) this.showScreenshot()
            else this.closePanel()
          }
        }}
      >
        <header>
          <div class="header-tools">
            ${
              composingPost && this.viewport.matches
                ? html`<button
                    class="tool"
                    data-close
                    aria-label=${copy.close}
                    @click=${this.closePanel}
                  >
                    ${icon('back')}
                  </button>`
                : nothing
            }
            <span class="brand" aria-hidden="true">
              ${
                logo && logo !== this.failedLogo
                  ? html`<img
                      src=${logo}
                      referrerpolicy="no-referrer"
                      alt=""
                      @error=${() => {
                        this.failedLogo = logo
                        this.requestUpdate()
                      }}
                    />`
                  : title.slice(0, 1)
              }
            </span>
            ${
              composingPost
                ? nothing
                : html`<span class="header-spacer"></span>
                    <button
                      class="tool resize"
                      aria-label=${this.expanded ? copy.reduce : copy.expand}
                      aria-pressed=${String(this.expanded)}
                      @click=${() => {
                        const scrollTop = this.scroller?.scrollTop
                        this.expanded = !this.expanded
                        this.requestUpdate()
                        void this.updateComplete.then(() => {
                          if (this.scroller && scrollTop !== undefined)
                            this.scroller.scrollTop = scrollTop
                        })
                      }}
                    >
                      ${icon(this.expanded ? 'reduce' : 'expand')}
                    </button>
                    <button
                      class="tool"
                      data-close
                      aria-label=${copy.close}
                      @click=${this.closePanel}
                    >
                      ${icon('close')}
                    </button>`
            }
          </div>
          <h2 id="community-name" dir="auto">${title}</h2>
        </header>
        <section
          id="content"
          role="tabpanel"
          tabindex="0"
          aria-labelledby=${this.current ? `tab-${this.current}` : 'community-name'}
        >
          ${this.current === 'post' ? this.renderComposer() : nothing}
          ${this.current && this.current !== 'post' ? html`<h3 class="section-title">${copy[this.current]}</h3>` : nothing}
          ${this.renderContent()}
        </section>
        ${
          views.length
            ? html`<nav role="tablist" aria-label=${copy.open}>
                ${views.map(
                  (view) => html`
                    <button
                      id=${`tab-${view}`}
                      role="tab"
                      aria-controls="content"
                      aria-selected=${String(view === this.current)}
                      tabindex=${view === this.current ? 0 : -1}
                      @click=${() => this.select(view)}
                      @keydown=${(event: KeyboardEvent) => this.navigateTabs(event, view, views)}
                    >
                      ${icon(view)}${copy[view]}
                    </button>
                  `,
                )}
              </nav>`
            : nothing
        }
      </dialog>
    `
  }
}
