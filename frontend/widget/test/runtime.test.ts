import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'

import type { WidgetContent, WidgetView } from '../src/api/contract'
import { GROUPHER_WIDGET_TAG, GroupherWidgetElement } from '../src/element/GroupherWidget'

const end = new URL('https://widget.example/api/widget/graphql?widgetId=w_AAECAwQFBgcICQoLDA0ODw')
const content = (view: WidgetView): WidgetContent => ({
  view,
  viewAllUrl: 'https://widget.example/community/' + view,
  items: [
    {
      id: '42',
      innerId: 42,
      title: 'Published ' + view,
      url: 'https://widget.example/p/42',
      summary: 'First post',
      publishedAt: null,
      depth: null,
      group: null,
    },
  ],
})
const initial = {
  community: { title: 'Home community', slug: 'home', logo: null },
  content: content('post'),
  views: ['post', 'kanban', 'doc'],
}
const respond = (data: unknown) => Promise.resolve(Response.json({ data }))
const mount = () => {
  const widget = document.createElement(GROUPHER_WIDGET_TAG) as GroupherWidgetElement
  widget.endpoint = end
  const trigger = document.createElement('button')
  document.body.append(trigger, widget)
  return { widget, trigger, root: widget.shadowRoot! }
}
let small = false
beforeEach(() => {
  small = false
  vi.stubGlobal('matchMedia', () => ({
    matches: small,
    addEventListener() {},
    removeEventListener() {},
  }))
  // jsdom provides a DOM dialog but has no browser focus/top-layer implementation.
  HTMLDialogElement.prototype.show = function () {
    this.open = true
  }
  HTMLDialogElement.prototype.showModal = function () {
    this.open = true
  }
  HTMLDialogElement.prototype.close = function () {
    this.open = false
  }
  if (!customElements.get(GROUPHER_WIDGET_TAG))
    customElements.define(GROUPHER_WIDGET_TAG, GroupherWidgetElement)
})
afterEach(() => {
  document.body.replaceChildren()
  vi.unstubAllGlobals()
})

describe('mounted Widget', () => {
  it('uses the host document language for tab labels and the active heading', async () => {
    const previousLang = document.documentElement.lang
    document.documentElement.lang = 'zh-CN'
    try {
      vi.stubGlobal(
        'fetch',
        vi.fn(() =>
          respond({
            widgetBootstrap: { ...initial, views: ['post', 'kanban', 'changelog', 'doc'] },
          }),
        ),
      )
      const { widget, trigger, root } = mount()
      await widget.togglePanel(trigger)
      await vi.waitFor(() => expect(root.querySelectorAll('[role=tab]')).toHaveLength(4))
      expect([...root.querySelectorAll('[role=tab]')].map((tab) => tab.textContent.trim())).toEqual(
        ['讨论', '看板', '更新日志', '文档'],
      )
      expect(root.querySelector('.section-title')).toBeNull()
      expect(root.querySelector('textarea')?.getAttribute('placeholder')).toBe(
        '你希望这里增加什么功能？',
      )
    } finally {
      document.documentElement.lang = previousLang
    }
  })

  it('bootstraps once, renders enabled tabs, reuses cached views and restores focus and scroll', async () => {
    const fetcher = vi
      .fn()
      .mockImplementationOnce(() => respond({ widgetBootstrap: initial }))
      .mockImplementationOnce(() => respond({ widgetDocTree: content('doc') }))
    vi.stubGlobal('fetch', fetcher)
    const { widget, trigger, root } = mount()
    await widget.togglePanel(trigger)
    await vi.waitFor(() => expect(root.textContent).toContain('Published post'))
    expect(fetcher).toHaveBeenCalledTimes(1)
    expect(fetcher.mock.calls[0]).toMatchObject([
      end,
      {
        credentials: 'omit',
        method: 'POST',
        body: '{"operation":"WidgetBootstrap","variables":{}}',
      },
    ])
    expect(root.querySelectorAll('[role=tab]')).toHaveLength(3)
    const scroller = root.querySelector<HTMLElement>('[role=tabpanel]')!
    scroller.scrollTop = 35
    expect(root.querySelector('.resize')).toBeNull()
    root.querySelector<HTMLElement>('#tab-doc')!.click()
    await vi.waitFor(() => expect(root.textContent).toContain('Published doc'))
    expect(fetcher.mock.calls[1][1].body).toContain('WidgetDocTree')
    root.querySelector<HTMLElement>('.resize')!.click()
    await widget.updateComplete
    expect(root.querySelector('dialog')?.classList.contains('wide')).toBe(true)
    root.querySelector<HTMLElement>('#tab-post')!.click()
    await widget.updateComplete
    expect(scroller.scrollTop).toBe(35)
    root.querySelector('dialog')!.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape' }))
    expect(document.activeElement).toBe(trigger)
    await widget.togglePanel(trigger)
    expect(fetcher).toHaveBeenCalledTimes(2)
  })

  it('distinguishes errors, retry, empty results and no enabled views', async () => {
    vi.stubGlobal(
      'fetch',
      vi
        .fn()
        .mockResolvedValueOnce(Response.json({ errors: [{ message: 'Denied' }] }, { status: 403 }))
        .mockImplementationOnce(() =>
          respond({ widgetBootstrap: { ...initial, content: { ...content('post'), items: [] } } }),
        )
        .mockImplementationOnce(() =>
          respond({ widgetBootstrap: { ...initial, views: [], content: null } }),
        ),
    )
    const { widget, trigger, root } = mount()
    await widget.togglePanel(trigger)
    await vi.waitFor(() => expect(root.querySelector('[role=alert]')).not.toBeNull())
    root.querySelector<HTMLElement>('.retry')!.click()
    await vi.waitFor(() => expect(root.textContent).toContain('Nothing published'))
    widget.remove()
    const other = mount()
    await other.widget.togglePanel(other.trigger)
    await vi.waitFor(() => expect(other.root.textContent).toContain('No public content'))
    expect(other.root.querySelector('[role=tablist]')).toBeNull()
  })

  it('restores mobile background scrolling and cancels reads on teardown', async () => {
    small = true
    document.documentElement.style.overflow = 'auto'
    let signal!: AbortSignal
    vi.stubGlobal(
      'fetch',
      vi.fn((_url, init) => {
        signal = init.signal
        return new Promise(() => {})
      }),
    )
    const { widget, trigger, root } = mount()
    await widget.togglePanel(trigger)
    expect(root.querySelector('dialog')?.getAttribute('aria-modal')).toBe('true')
    expect(document.documentElement.style.overflow).toBe('hidden')
    widget.remove()
    expect(signal.aborted).toBe(true)
    expect(document.documentElement.style.overflow).toBe('auto')
    expect(document.activeElement).toBe(trigger)
  })
})
