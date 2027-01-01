import { renderHook } from '@testing-library/react'

import { DSB_ROUTE } from '~/const/route'
import { makeStoreWrapper } from '~/hooks/__test__/makeStoreWrapper'
import useDsbCrumbItems, { type TDsbCrumbNode } from '~/hooks/useDsbCrumbItems'
import useDsbTab from '~/hooks/useDsbTab'
import useDsbTabs, { type TDsbTabs } from '~/hooks/useDsbTabs'

describe('Dashboard navigation', () => {
  const initialUrl = window.location.href
  afterEach(() => window.history.replaceState(null, '', initialUrl))

  it('parses main and sub tabs and defaults to overview', () => {
    window.history.replaceState(null, '', '/acme/threads/posts')
    const { result } = renderHook(() => useDsbTab())
    expect(result.current.mainTab).toBe('threads')
    expect(result.current.subTab).toBe('posts')

    window.history.replaceState(null, '', '/acme')
    const overview = renderHook(() => useDsbTab()).result
    expect(overview.current.mainTab).toBe(DSB_ROUTE.OVERVIEW)
    expect(overview.current.subTab).toBeNull()
  })

  it('builds hrefs and resolves activeTab from layout segments', () => {
    window.history.replaceState(null, '', '/acme/third-part/integrations')

    const cfg: TDsbTabs = {
      segment: 'third-part',
      items: [
        { slug: 'integrations', title: 'dsb.third_part.analytics' },
        { slug: 'email', title: 'dsb.third_part.email', segment: 'third-part/email' },
      ],
    }

    const wrapper = makeStoreWrapper({ community: { slug: 'acme' } })
    const { result } = renderHook(() => useDsbTabs(cfg), { wrapper })

    expect(result.current.activeTab).toBe('integrations')
    expect(result.current.items[0].href).toBe('/acme/third-part/integrations')
    expect(result.current.items[1].href).toBe('/acme/third-part/email')
  })

  it('builds the email breadcrumb chain using seg and toSeg', () => {
    window.history.replaceState(null, '', '/acme/third-part/email')
    const root: TDsbCrumbNode = {
      title: 'dsb.third_part.analytics',
      seg: 'third-part',
      toSeg: 'integrations',
      children: [{ title: 'dsb.third_part.email', seg: 'third-part/email' }],
    }
    const wrapper = makeStoreWrapper({ community: { slug: 'acme' } })
    const { result } = renderHook(() => useDsbCrumbItems(root), { wrapper })
    expect(result.current).toHaveLength(2)
    expect(result.current[0].path).toBe('/acme/integrations')
    expect(result.current[1].path).toBe('')
  })

  it('omits Settings tabs whose destination is not admitted', () => {
    window.history.replaceState(null, '', '/acme/appearance/theme')
    const cfg: TDsbTabs = {
      segment: 'appearance',
      items: [
        { slug: 'layout', title: 'dsb.appearance.layout', segment: '' },
        { slug: 'theme', title: 'dsb.appearance.theme' },
        { slug: 'wallpaper', title: 'dsb.appearance.wallpaper' },
      ],
    }
    const StoreWrapper = makeStoreWrapper({
      community: { slug: 'acme' },
    })
    const { result } = renderHook(() => useDsbTabs(cfg, (path) => path === 'appearance/theme'), {
      wrapper: StoreWrapper,
    })
    expect(result.current.activeTab).toBe('theme')
    expect(result.current.items.map(({ slug }) => slug)).toEqual(['theme'])
  })
})
