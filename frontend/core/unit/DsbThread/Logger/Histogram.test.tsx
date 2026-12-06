import { fireEvent, render, screen } from '@testing-library/react'
import { describe, expect, it, vi } from 'vitest'

import Histogram from './Histogram'

vi.mock('~/hooks/useTrans', () => ({ default: () => ({ t: (key: string) => key }) }))

describe('日志概览选区', () => {
  it('拖选保留全部日桶，并用 UTC 半开区间通知列表', () => {
    const onSelect = vi.fn()
    const buckets = [
      { day: '2026-12-01', info: 1, warning: 2, error: 0 },
      { day: '2026-12-02', info: 3, warning: 0, error: 1 },
      { day: '2026-12-03', info: 0, warning: 0, error: 0 },
    ]
    const view = render(<Histogram buckets={buckets} onSelect={onSelect} />)
    const buttons = screen.getAllByRole('button')
    fireEvent.pointerDown(buttons[0])
    fireEvent.pointerUp(buttons[1])
    const selection = { after: '2026-12-01T00:00:00.000Z', before: '2026-12-03T00:00:00.000Z' }
    expect(onSelect).toHaveBeenCalledWith(selection)
    view.rerender(<Histogram buckets={buckets} onSelect={onSelect} selection={selection} />)
    expect(screen.getAllByRole('button')).toHaveLength(3)
    expect(screen.getAllByRole('button', { pressed: true })).toHaveLength(2)
  })
})
