import { WIDGET_EVENT, WIDGET_GRAPHQL_ROUTE } from '@groupher/contracts/widget'

import type { Appearance } from './appearance'
import { createLauncher } from './launcher'

export interface WidgetPageContext {
  title?: string
  url?: string
  pageKey?: string
  businessObjectKey?: string
  stateKey?: string
}

export interface WidgetRuntime {
  locate(trigger: HTMLElement, ref: string): Promise<void>
  toggle(trigger: HTMLElement): void
  dispose(): void
  updateContext?(context: WidgetPageContext | null): void
}

export interface WidgetInstallation {
  widgetId: string
  dispose(): void
}

const report = (message: string, cause?: unknown): void => {
  window.dispatchEvent(new CustomEvent(WIDGET_EVENT.ERROR, { detail: { message, cause } }))
  console.error('[Groupher Widget]', message)
}

function loadModule(url: URL, nonce: string): Promise<void> {
  return new Promise((resolve, reject) => {
    const script = document.createElement('script')
    script.type = 'module'
    script.src = url.href
    script.crossOrigin = 'anonymous'
    if (nonce) script.nonce = nonce
    script.onload = () => {
      script.remove()
      resolve()
    }
    script.onerror = () => {
      script.remove()
      reject(new Error('Widget module unavailable'))
    }
    document.head.append(script)
  })
}

/** Install the launcher. Its first click loads Lit and requests content. */
export function installWidget(script: HTMLScriptElement, asset: string): void {
  const { widgetId } = script.dataset
  if (!widgetId || !/^w_[A-Za-z0-9_-]{22}$/.test(widgetId)) {
    report('Invalid Widget ID')
    return
  }
  const existing = window.__groupherWidgetLoaderState
  if (existing) {
    if (existing.widgetId !== widgetId) report('Conflicting Widget ID')
    return
  }

  const moduleUrl = new URL(asset, script.src)
  const endpoint = new URL(`${WIDGET_GRAPHQL_ROUTE}?widgetId=${widgetId}`, script.src)
  let loading = false
  let disposed = false
  let runtime: WidgetRuntime | undefined
  const initialPageKey = script.dataset.pageKey?.trim()
  let latestContext: WidgetPageContext | null = {
    pageKey: initialPageKey || window.location.pathname,
  }

  const validContext = (payload: unknown): payload is WidgetPageContext | null => {
    if (payload === null) return true
    if (typeof payload !== 'object' || Array.isArray(payload)) return false
    const { pageKey, businessObjectKey, stateKey } = payload as WidgetPageContext
    const valid = (value: unknown) => typeof value === 'string' && !!value.trim()
    if (pageKey === undefined && businessObjectKey === undefined && stateKey === undefined)
      return true
    return (
      valid(pageKey) &&
      [businessObjectKey, stateKey].every((value) => value === undefined || valid(value))
    )
  }

  window.GroupherWidget = (name, payload) => {
    if (name !== 'update') return
    if (!validContext(payload)) {
      report('Invalid page context')
      return
    }
    latestContext = payload
    runtime?.updateContext?.(latestContext)
  }

  async function mount() {
    const response = await fetch(endpoint, { credentials: 'omit', referrerPolicy: 'origin' })
    if (!response.ok) throw new Error(response.statusText)
    const appearance = (await response.json()) as Appearance
    if (disposed) return
    const { host, root, button } = createLauncher(script.nonce, appearance)
    cleanup = () => host.remove()
    document.body.append(host)

    async function open(ref?: string): Promise<void> {
      if (disposed || loading) return
      if (runtime) {
        runtime.toggle(button)
        return
      }

      loading = true
      try {
        await loadModule(moduleUrl, script.nonce)
        if (disposed) return
        const createRuntime = window.__groupherWidgetCreateRuntime
        if (!createRuntime) throw new Error('Missing runtime')
        runtime = createRuntime(endpoint, root, appearance.wallpaper, latestContext)
        if (ref) await runtime.locate(button, ref)
        else runtime.toggle(button)
      } catch (cause) {
        report('Widget unavailable. Retry.', cause)
      } finally {
        loading = false
      }
    }

    button.addEventListener('click', () => void open())
    const match = /^#groupher-annotation=([A-Za-z0-9._-]{1,4096})$/.exec(location.hash)
    if (match) {
      history.replaceState(history.state, '', location.pathname + location.search)
      void open(match[1])
    }
  }

  let cleanup: (() => void) | undefined
  window.__groupherWidgetLoaderState = {
    widgetId,
    dispose() {
      disposed = true
      runtime?.dispose()
      runtime = undefined
      cleanup?.()
      delete window.__groupherWidgetLoaderState
    },
  }
  void mount().catch((error) => {
    if (!disposed) report('Appearance unavailable', error)
  })
}
