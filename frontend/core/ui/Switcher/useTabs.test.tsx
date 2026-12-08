import { act, renderHook } from '@testing-library/react'
import { describe, expect, it, vi } from 'vitest'

import useTabs from './useTabs'

const items = [{ key: 'first' }, { key: 'disabled', disabled: true }, { key: 'last' }] as const

describe('Tabs selection', () => {
  it.each([
    ['ArrowRight', 0, 'last', 2],
    ['ArrowDown', 0, 'last', 2],
    ['ArrowLeft', 0, 'last', 2],
    ['ArrowUp', 2, 'first', 0],
    ['Home', 2, 'first', 0],
    ['End', 0, 'last', 2],
  ])('handles %s without selecting disabled tabs', (key, index, expected, nextIndex) => {
    const onChange = vi.fn()
    const { result } = renderHook(() => useTabs(items, index === 0 ? 'first' : 'last', onChange))
    const preventDefault = vi.fn()

    act(() => result.current.handleKeyDown({ key, preventDefault }, index))

    expect(preventDefault).toHaveBeenCalledOnce()
    expect(onChange).toHaveBeenCalledExactlyOnceWith(expected, items[nextIndex], nextIndex)
  })

  it('renders the first enabled tab for an invalid active key while preserving callback indices', () => {
    const onChange = vi.fn()
    const { result } = renderHook(() => useTabs(items, 'missing', onChange))

    expect(result.current.renderActiveKey).toBe('first')
    act(() => result.current.handleChange(0))
    expect(onChange).toHaveBeenCalledExactlyOnceWith('first', items[0], 0)
  })

  it('ignores active, disabled, out-of-range and unrelated key selections', () => {
    const onChange = vi.fn()
    const { result } = renderHook(() => useTabs(items, 'first', onChange))
    const preventDefault = vi.fn()

    act(() => {
      result.current.handleChange(0)
      result.current.handleChange(1)
      result.current.handleChange(9)
      result.current.handleKeyDown({ key: 'Escape', preventDefault }, 0)
    })

    expect(onChange).not.toHaveBeenCalled()
    expect(preventDefault).not.toHaveBeenCalled()
  })

  it.each([
    { tabs: [] },
    { tabs: [{ key: 'only' }] },
    { tabs: [{ key: 'disabled', disabled: true }] },
  ])('does not move a zero or one enabled item list', ({ tabs }) => {
    const onChange = vi.fn()
    const { result } = renderHook(() => useTabs(tabs, 'only', onChange))
    act(() => result.current.handleKeyDown({ key: 'ArrowRight', preventDefault: vi.fn() }, 0))
    expect(onChange).not.toHaveBeenCalled()
  })
})
