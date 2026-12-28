import { WIDGET_EVENT } from '@groupher/contracts/widget'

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
      reject(new Error('Could not load Widget. Click to retry.'))
    }
    document.head.append(script)
  })
}

/** Install the launcher. Its first click loads Lit and requests content. */
export function installWidget(script: HTMLScriptElement, asset: string): void {
  const { widgetId } = script.dataset
  if (!widgetId || !/^w_[A-Za-z0-9_-]{22}$/.test(widgetId)) {
    report('Invalid Widget installation. Copy the current snippet from Dash.')
    return
  }
  const existing = window.__groupherWidgetLoaderState
  if (existing) {
    if (existing.widgetId !== widgetId) report('Only one Widget installation can run on this page.')
    return
  }

  const moduleUrl = new URL(asset, script.src)
  const endpoint = new URL('/api/graphql', script.src)
  endpoint.searchParams.set('widgetId', widgetId)
  let loading = false
  let disposed = false
  let runtime: WidgetRuntime | undefined
  const initialPageKey = script.dataset.pageKey?.trim()
  let latestContext: WidgetPageContext | null | undefined = initialPageKey
    ? { pageKey: initialPageKey }
    : undefined

  const validContext = (payload: unknown): payload is WidgetPageContext | null => {
    if (payload === null) return true
    if (typeof payload !== 'object' || Array.isArray(payload)) return false
    const context = payload as WidgetPageContext
    const hasIdentity =
      context.pageKey !== undefined ||
      context.businessObjectKey !== undefined ||
      context.stateKey !== undefined
    if (!hasIdentity) return true
    if (typeof context.pageKey !== 'string' || !context.pageKey.trim()) return false
    return [context.businessObjectKey, context.stateKey].every(
      (value) => value === undefined || (typeof value === 'string' && !!value.trim()),
    )
  }

  const updateContext = (payload: unknown): void => {
    if (!validContext(payload)) {
      report('Invalid page context')
      return
    }
    latestContext = payload
    runtime?.updateContext?.(latestContext)
  }

  window.GroupherWidget = (name, payload) => {
    if (name === 'update') updateContext(payload)
  }

  async function mount() {
    const response = await fetch(endpoint, { credentials: 'omit', referrerPolicy: 'origin' })
    if (!response.ok) throw new Error('Widget appearance unavailable')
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
        if (!window.__groupherWidgetCreateRuntime) throw new Error('Widget runtime unavailable.')
        runtime = window.__groupherWidgetCreateRuntime(
          endpoint,
          root,
          appearance.wallpaper,
          latestContext,
        )
        if (ref) await runtime.locate(button, ref)
        else runtime.toggle(button)
      } catch (cause) {
        report('Unable to open Widget. Click to retry.', cause)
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
    if (!disposed) report('Unable to load Widget appearance.', error)
  })
}
