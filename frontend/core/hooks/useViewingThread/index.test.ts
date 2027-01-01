import { renderHook } from '@testing-library/react'

import { COLOR } from '~/const/colors'
import METRIC from '~/const/metric'
import { THREAD } from '~/const/thread'
import { makeStoreWrapper } from '~/hooks/__test__/makeStoreWrapper'
import useMetric from '~/hooks/useMetric'
import useTopbar from '~/hooks/useTopbar'
import useViewingThread from '~/hooks/useViewingThread'

describe('Thread and topbar by host metric', () => {
  const initialUrl = window.location.href
  afterEach(() => window.history.replaceState(null, '', initialUrl))

  it('resolves the community thread and topbar but forces POST and hides the topbar on landing', () => {
    window.history.replaceState(null, '', '/acme/changelog')
    const dashboard = { topbarEnabled: true, topbarBg: COLOR.BLACK }
    const community = renderHook(
      () => ({
        thread: useViewingThread(),
        topbar: useTopbar(),
      }),
      { wrapper: makeStoreWrapper({ metric: METRIC.COMMUNITY, dashboard }) },
    ).result
    expect.soft(community.current.thread).toBe(THREAD.CHANGELOG)
    expect.soft(community.current.topbar.hasTopbar).toBe(true)

    const landing = renderHook(
      () => ({
        thread: useViewingThread(),
        topbar: useTopbar(),
        metric: useMetric(),
        lower: useMetric('lowercase'),
      }),
      { wrapper: makeStoreWrapper({ metric: METRIC.LANDING, dashboard }) },
    ).result
    expect.soft(landing.current.thread).toBe(THREAD.POST)
    expect.soft(landing.current.topbar.hasTopbar).toBe(false)
    expect.soft(landing.current.metric).toBe(METRIC.LANDING)
    expect.soft(landing.current.lower).toBe(METRIC.LANDING.toLowerCase())
  })

  it('resolves thread from detail pathname segments', () => {
    window.history.replaceState(null, '', '/acme/changelog/42')

    const result = renderHook(() => useViewingThread(), {
      wrapper: makeStoreWrapper({ metric: METRIC.COMMUNITY }),
    }).result

    expect(result.current).toBe(THREAD.CHANGELOG)
  })
})
