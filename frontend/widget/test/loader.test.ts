import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'

import { installWidget } from '../src/loader/install'

const id = 'w_AAECAwQFBgcICQoLDA0ODw'
const install = (widgetId = id) => {
  const script = document.createElement('script')
  script.src = 'https://widget.example/widget/v1.js'
  script.dataset.widgetId = widgetId
  installWidget(script, 'assets/runtime.js')
}

beforeEach(() => {
  vi.stubGlobal(
    'fetch',
    vi.fn(async () =>
      Response.json({
        theme: 'dark',
        wallpaper: 'none',
        accentLight: '#112233',
        accentDark: '#445566',
        inkLight: '#ffffff',
        inkDark: '#ffffff',
      }),
    ),
  )
})

afterEach(() => {
  window.__groupherWidgetLoaderState?.dispose()
  delete window.__groupherWidgetCreateRuntime
  document.head.replaceChildren()
  document.body.replaceChildren()
  vi.unstubAllGlobals()
  vi.restoreAllMocks()
})

describe('script-only installation', () => {
  it('mounts one isolated launcher and loads one cross-origin module on first click', async () => {
    const error = vi.spyOn(console, 'error').mockImplementation(() => {})
    install()
    install()
    expect(document.head.querySelector('script')).toBeNull()
    expect(document.querySelector('groupher-widget-host')).toBeNull()
    await vi.waitFor(() =>
      expect(document.querySelectorAll('groupher-widget-host')).toHaveLength(1),
    )
    expect(fetch).toHaveBeenCalledOnce()
    expect(document.querySelector<HTMLElement>('groupher-widget-host')?.style.colorScheme).toBe(
      'dark',
    )
    const root = document.querySelector('groupher-widget-host')!.shadowRoot!
    const button = root.querySelector('button')!
    const toggle = vi.fn()
    const dispose = vi.fn()
    const updateContext = vi.fn()
    window.__groupherWidgetCreateRuntime = vi.fn(() => ({
      toggle,
      dispose,
      updateContext,
      locate: vi.fn(),
    }))
    window.GroupherWidget?.('update', { pageKey: 'cart', title: '购物车' })
    button.querySelector('svg')!.dispatchEvent(new MouseEvent('click', { bubbles: true }))
    button.click()
    const modules = document.head.querySelectorAll('script')
    expect(modules).toHaveLength(1)
    expect(modules[0].src).toBe('https://widget.example/widget/assets/runtime.js')
    expect(modules[0].crossOrigin).toBe('anonymous')
    modules[0].dispatchEvent(new Event('load'))
    await vi.waitFor(() => expect(toggle).toHaveBeenCalledWith(button))
    expect(window.__groupherWidgetCreateRuntime).toHaveBeenCalledWith(
      new URL('https://widget.example/api/widget/graphql?widgetId=' + id),
      root,
      'none',
      { pageKey: 'cart', title: '购物车' },
    )
    window.GroupherWidget?.('update', {
      pageKey: 'orders',
      businessObjectKey: 'order:1001',
      stateKey: 'modal:1001',
    })
    expect(updateContext).toHaveBeenCalledTimes(1)
    expect(updateContext).toHaveBeenLastCalledWith({
      pageKey: 'orders',
      businessObjectKey: 'order:1001',
      stateKey: 'modal:1001',
    })

    for (const payload of [
      { pageKey: 'orders', businessObjectKey: 42 },
      { pageKey: 'orders', stateKey: '   ' },
      { businessObjectKey: 'order:1001' },
    ]) {
      window.GroupherWidget?.('update', payload)
    }
    expect(updateContext).toHaveBeenCalledTimes(1)
    expect(updateContext).toHaveBeenLastCalledWith({
      pageKey: 'orders',
      businessObjectKey: 'order:1001',
      stateKey: 'modal:1001',
    })
    expect(error).toHaveBeenCalledTimes(3)

    window.GroupherWidget?.('update', { pageKey: 'checkout' })
    expect(updateContext).toHaveBeenLastCalledWith({ pageKey: 'checkout' })
    button.click()
    expect(toggle).toHaveBeenCalledTimes(2)
    window.__groupherWidgetLoaderState!.dispose()
    expect(document.querySelector('groupher-widget-host')).toBeNull()
    button.click()
    expect(dispose).toHaveBeenCalledOnce()
    expect(toggle).toHaveBeenCalledTimes(2)
  })

  it('supplies a path-only identity for a snippet copied from Dash', async () => {
    const href = window.location.href
    window.history.replaceState(null, '', '/customers/settings?token=private#dialog')
    try {
      install()
      const getHost = () => document.querySelector('groupher-widget-host')
      await vi.waitFor(() => expect(getHost()).not.toBeNull())
      const root = getHost()!.shadowRoot!
      window.__groupherWidgetCreateRuntime = vi.fn(() => ({
        toggle: vi.fn(),
        dispose: vi.fn(),
        locate: vi.fn(),
      }))
      root.querySelector('button')!.click()
      document.head.querySelector('script')!.dispatchEvent(new Event('load'))
      await vi.waitFor(() =>
        expect(window.__groupherWidgetCreateRuntime).toHaveBeenCalledWith(
          expect.any(URL),
          root,
          'none',
          { pageKey: '/customers/settings' },
        ),
      )
    } finally {
      window.history.replaceState(null, '', href)
    }
  })

  it('rejects a different second installation and permits another click after a load error', async () => {
    const error = vi.spyOn(console, 'error').mockImplementation(() => {})
    install()
    install('w_BAECAwQFBgcICQoLDA0ODw')
    expect(error).toHaveBeenCalledOnce()
    expect(window.__groupherWidgetLoaderState?.widgetId).toBe(id)
    await vi.waitFor(() => expect(document.querySelector('groupher-widget-host')).not.toBeNull())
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
