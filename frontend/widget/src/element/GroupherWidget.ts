import { LitElement, html, nothing, unsafeCSS } from 'lit'

import { bootstrap, readView } from '../api/client'
import { VIEWS, type WidgetBootstrap, type WidgetContent, type WidgetView } from '../api/contract'
import { publicLink, renderContent } from '../components/ContentList'
import { widgetCopy } from '../components/copy'
import { icon } from '../components/icons'

import widgetStyles from '../styles.css?inline'

export const GROUPHER_WIDGET_TAG = 'groupher-widget'

export class GroupherWidgetElement extends LitElement {
  static styles = unsafeCSS(widgetStyles)

  endpoint!: URL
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
  private trigger?: HTMLElement
  private viewport = window.matchMedia('(max-width: 520px)')
  private overflow?: string

  private get dialog() {
    return this.renderRoot.querySelector('dialog')!
  }
  private get scroller() {
    return this.renderRoot.querySelector<HTMLElement>('[role="tabpanel"]')
  }

  connectedCallback() {
    super.connectedCallback()
    this.viewport.addEventListener('change', this.resize)
  }

  disconnectedCallback() {
    this.viewport.removeEventListener('change', this.resize)
    this.requests.abort()
    this.closePanel()
    super.disconnectedCallback()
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
    this.present()
    if (!this.installation) void this.load()
  }

  private closePanel = () => {
    if (!this.opened) return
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
    return content ? renderContent(content) : html`<p class="notice">${copy.noViews}</p>`
  }

  protected render() {
    const copy = widgetCopy()
    const title = this.installation?.community.title || copy.open
    const logo = publicLink(this.installation?.community.logo ?? null)
    const views = VIEWS.filter((view) => this.installation?.views.includes(view))
    return html`
      <dialog
        class=${this.expanded ? 'wide' : ''}
        aria-labelledby="community-name"
        aria-modal=${String(this.viewport.matches)}
        @cancel=${(event: Event) => {
          event.preventDefault()
          this.closePanel()
        }}
        @keydown=${(event: KeyboardEvent) => {
          if (event.key === 'Escape') {
            event.preventDefault()
            event.stopPropagation()
            this.closePanel()
          }
        }}
      >
        <header>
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
          <h2 id="community-name" dir="auto">${title}</h2>
          <button
            class="tool resize"
            aria-label=${this.expanded ? copy.reduce : copy.expand}
            aria-pressed=${String(this.expanded)}
            @click=${() => {
              this.expanded = !this.expanded
              this.requestUpdate()
            }}
          >
            ${icon(this.expanded ? 'reduce' : 'expand')}
          </button>
          <button class="tool" data-close aria-label=${copy.close} @click=${this.closePanel}>
            ${icon('close')}
          </button>
        </header>
        <section
          id="content"
          role="tabpanel"
          tabindex="0"
          aria-labelledby=${this.current ? `tab-${this.current}` : 'community-name'}
        >
          ${this.current ? html`<h3 class="section-title">${copy[this.current]}</h3>` : nothing}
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
