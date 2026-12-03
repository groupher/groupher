import { afterEach, describe, expect, it, vi } from 'vitest'

import { installWidget } from '../src/loader/install'

const id = 'w_AAECAwQFBgcICQoLDA0ODw'
const install = (widgetId = id) => {
  const script = document.createElement('script')
  script.src = 'https://widget.example/widget/v1.js'
  script.dataset.widgetId = widgetId
  script.dataset.trigger = 'custom'
  installWidget(script, 'assets/runtime.js')
}

afterEach(() => {
  window.__groupherWidgetLoaderState?.dispose()
  delete window.__groupherWidgetCreateRuntime
  document.head.replaceChildren()
  document.body.replaceChildren()
  vi.restoreAllMocks()
})

describe('custom-trigger installation', () => {
  it('loads one cross-origin module on first click, including buttons inserted after install', async () => {
    install()
    install()
    expect(document.head.querySelector('script')).toBeNull()
    document.body.innerHTML = '<button data-groupher-trigger><span>Open</span></button>'
    const button = document.querySelector('button')!
    const toggle = vi.fn()
    const dispose = vi.fn()
    window.__groupherWidgetCreateRuntime = vi.fn(() => ({ toggle, dispose }))
    button.querySelector('span')!.click()
    button.click()
    const modules = document.head.querySelectorAll('script')
    expect(modules).toHaveLength(1)
    expect(modules[0].src).toBe('https://widget.example/widget/assets/runtime.js')
    expect(modules[0].crossOrigin).toBe('anonymous')
    modules[0].dispatchEvent(new Event('load'))
    await vi.waitFor(() => expect(toggle).toHaveBeenCalledWith(button))
    expect(window.__groupherWidgetCreateRuntime).toHaveBeenCalledWith(
      new URL('https://widget.example/api/graphql?widgetId=' + id),
    )
    button.click()
    expect(toggle).toHaveBeenCalledTimes(2)
    window.__groupherWidgetLoaderState!.dispose()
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
    document.body.innerHTML = '<button data-groupher-trigger>Open</button>'
    document.querySelector('button')!.click()
    document.querySelector('script')!.dispatchEvent(new Event('error'))
    await vi.waitFor(() => expect(error).toHaveBeenCalledTimes(2))
    document.querySelector('button')!.click()
    expect(document.head.querySelector('script')).not.toBeNull()
  })
})
