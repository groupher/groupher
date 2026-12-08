import { afterEach, describe, expect, it, vi } from 'vitest'

import { installWidget } from '../src/loader/install'

const id = 'w_AAECAwQFBgcICQoLDA0ODw'
const install = (widgetId = id) => {
  const script = document.createElement('script')
  script.src = 'https://widget.example/widget/v1.js'
  script.dataset.widgetId = widgetId
  installWidget(script, 'assets/runtime.js')
}

afterEach(() => {
  window.__groupherWidgetLoaderState?.dispose()
  delete window.__groupherWidgetCreateRuntime
  document.head.replaceChildren()
  document.body.replaceChildren()
  vi.restoreAllMocks()
})

describe('script-only installation', () => {
  it('mounts one isolated launcher and loads one cross-origin module on first click', async () => {
    install()
    install()
    expect(document.head.querySelector('script')).toBeNull()
    expect(document.querySelectorAll('groupher-widget-host')).toHaveLength(1)
    const root = document.querySelector('groupher-widget-host')!.shadowRoot!
    const button = root.querySelector('button')!
    const toggle = vi.fn()
    const dispose = vi.fn()
    window.__groupherWidgetCreateRuntime = vi.fn(() => ({ toggle, dispose }))
    button.querySelector('svg')!.dispatchEvent(new MouseEvent('click', { bubbles: true }))
    button.click()
    const modules = document.head.querySelectorAll('script')
    expect(modules).toHaveLength(1)
    expect(modules[0].src).toBe('https://widget.example/widget/assets/runtime.js')
    expect(modules[0].crossOrigin).toBe('anonymous')
    modules[0].dispatchEvent(new Event('load'))
    await vi.waitFor(() => expect(toggle).toHaveBeenCalledWith(button))
    expect(window.__groupherWidgetCreateRuntime).toHaveBeenCalledWith(
      new URL('https://widget.example/api/graphql?widgetId=' + id),
      root,
    )
    button.click()
    expect(toggle).toHaveBeenCalledTimes(2)
    window.__groupherWidgetLoaderState!.dispose()
    expect(document.querySelector('groupher-widget-host')).toBeNull()
    button.click()
    expect(dispose).toHaveBeenCalledOnce()
    expect(toggle).toHaveBeenCalledTimes(2)
  })

  it('rejects a different second installation and permits another click after a load error', async () => {
    const error = vi.spyOn(console, 'error').mockImplementation(() => {})
    install()
    install('w_BAECAwQFBgcICQoLDA0ODw')
    expect(error).toHaveBeenCalledOnce()
    expect(window.__groupherWidgetLoaderState?.widgetId).toBe(id)
    const button = document
      .querySelector('groupher-widget-host')!
      .shadowRoot!.querySelector('button')!
    button.click()
    document.querySelector('script')!.dispatchEvent(new Event('error'))
    await vi.waitFor(() => expect(error).toHaveBeenCalledTimes(2))
    button.click()
    expect(document.head.querySelector('script')).not.toBeNull()
  })
})
