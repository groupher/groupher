import { renderHook } from '@testing-library/react'

import { COLOR } from '~/const/colors'
import { INLINE_TAG_LAYOUT, NAV_ACTIVE_LAYOUT } from '~/const/layout'
import { makeStoreWrapper } from '~/hooks/__test__/makeStoreWrapper'
import useInlineTagSalon from '~/hooks/useInlineTagSalon'
import useNavActiveLayoutSalon from '~/hooks/useNavActiveLayoutSalon'

describe('Dashboard layout overrides', () => {
  it('falls back to border and text when dashboard layouts are invalid', () => {
    const wrapper = makeStoreWrapper({
      dashboard: {
        inlineTagLayout: 'invalid-layout' as never,
        navActiveLayout: 'invalid-layout' as never,
      },
    })

    const { result } = renderHook(
      () => ({ tag: useInlineTagSalon({ color: COLOR.GREEN }), nav: useNavActiveLayoutSalon() }),
      { wrapper },
    )

    expect.soft(result.current.tag).toEqual(
      expect.objectContaining({
        wrapper: expect.stringContaining('border'),
      }),
    )
    expect.soft(result.current.nav.item).toContain('text-rainbow')
    expect.soft(result.current.nav.item).not.toContain('bg-rainbow')
  })

  it('prefers explicit layout prop over dashboard value', () => {
    const wrapper = makeStoreWrapper({
      dashboard: {
        inlineTagLayout: INLINE_TAG_LAYOUT.BORDER,
        navActiveLayout: NAV_ACTIVE_LAYOUT.TEXT,
      },
    })

    const { result } = renderHook(
      () => ({
        tag: useInlineTagSalon({ color: COLOR.GREEN, layout: INLINE_TAG_LAYOUT.SOLID }),
        nav: useNavActiveLayoutSalon({ layout: NAV_ACTIVE_LAYOUT.SOFT_BG }),
      }),
      { wrapper },
    )

    expect.soft(result.current.tag).toEqual(
      expect.objectContaining({
        wrapper: expect.stringContaining('rounded-md'),
        title: expect.stringContaining('text-white'),
      }),
    )
    expect.soft(result.current.nav.item).toContain('bg-rainbow')
    expect.soft(result.current.nav.item).toContain('Lite')
  })
})
