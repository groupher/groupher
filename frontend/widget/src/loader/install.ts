import { WIDGET_EVENT } from '@groupher/contracts/widget'

import { createLauncher } from './launcher'

export interface WidgetRuntime {
  toggle(trigger: HTMLElement): void
  dispose(): void
}

export interface WidgetInstallation {
  widgetId: string
  dispose(): void
}

const report = (message: string, cause?: unknown): void => {
  window.dispatchEvent(new CustomEvent(WIDGET_EVENT.ERROR, { detail: { message, cause } }))
  console.error('[Groupher Widget]', message, cause ?? '')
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
      reject(new Error('Could not load Widget. Click to try again.'))
    }
    document.head.append(script)
  })
}

/** Install the launcher. Its first click loads Lit and requests content. */
export function installWidget(script: HTMLScriptElement, asset: string): void {
  const { widgetId } = script.dataset
  if (!widgetId || widgetId.length !== 24 || !/^w_[A-Za-z0-9_-]{22}$/.test(widgetId)) {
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
  const { host, root, button } = createLauncher(script.nonce)
  let loading = false
  let disposed = false
  let runtime: WidgetRuntime | undefined

  async function click(): Promise<void> {
    if (loading) return
    if (runtime) {
      runtime.toggle(button)
      return
    }

    loading = true
    try {
      await loadModule(moduleUrl, script.nonce)
      if (disposed) return
      if (!window.__groupherWidgetCreateRuntime) throw new Error('Widget runtime unavailable.')
      runtime = window.__groupherWidgetCreateRuntime(endpoint, root)
      runtime.toggle(button)
    } catch (cause) {
      report('Unable to open Widget. Click to retry.', cause)
    } finally {
      loading = false
    }
  }

  button.addEventListener('click', click)
  window.__groupherWidgetLoaderState = {
    widgetId,
    dispose() {
      disposed = true
      button.removeEventListener('click', click)
      runtime?.dispose()
      host.remove()
      delete window.__groupherWidgetLoaderState
    },
  }
}
