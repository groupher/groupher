import { cleanup, fireEvent, render, screen } from '@testing-library/react'
import { afterEach, describe, expect, it, vi } from 'vitest'

import Histogram from './Histogram'

vi.mock('~/hooks/useTrans', () => ({ default: () => ({ t: (key: string) => key }) }))

afterEach(cleanup)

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
    fireEvent.pointerDown(buttons[0], { button: 0 })
    fireEvent.pointerUp(buttons[1], { button: 0 })
    const selection = { after: '2026-12-01T00:00:00.000Z', before: '2026-12-03T00:00:00.000Z' }
    expect(onSelect).toHaveBeenCalledWith(selection)
    view.rerender(<Histogram buckets={buckets} onSelect={onSelect} selection={selection} />)
    expect(screen.getAllByRole('button')).toHaveLength(3)
    expect(screen.getAllByRole('button', { pressed: true })).toHaveLength(2)
  })
  it.each(['pointerup', 'pointercancel', 'blur'])('图外 %s 后新选择不沿用旧起点', (event) => {
    const onSelect = vi.fn()
    const buckets = [
      { day: '2026-12-01', info: 1, warning: 0, error: 0 },
      { day: '2026-12-03', info: 1, warning: 0, error: 0 },
    ]
    render(<Histogram buckets={buckets} onSelect={onSelect} />)
    const buttons = screen.getAllByRole('button')
    fireEvent.pointerDown(buttons[0], { button: 0 })
    fireEvent(window, new Event(event))
    expect(onSelect).not.toHaveBeenCalled()
    fireEvent.pointerUp(buttons[1], { button: 0 })
    expect(onSelect).toHaveBeenCalledWith({
      after: '2026-12-03T00:00:00.000Z',
      before: '2026-12-04T00:00:00.000Z',
    })
  })

  it('键盘选择不使用尚未结束的指针起点', () => {
    const onSelect = vi.fn()
    render(
      <Histogram
        buckets={[
          { day: '2026-12-01', info: 1, warning: 0, error: 0 },
          { day: '2026-12-03', info: 1, warning: 0, error: 0 },
        ]}
        onSelect={onSelect}
      />,
    )
    const buttons = screen.getAllByRole('button')
    fireEvent.pointerDown(buttons[0], { button: 0 })
    fireEvent.keyDown(buttons[1], { key: 'Enter' })
    expect(onSelect).toHaveBeenCalledWith({
      after: '2026-12-03T00:00:00.000Z',
      before: '2026-12-04T00:00:00.000Z',
    })
  })
  it('屏幕阅读器的 click-only 激活可以选择日期，鼠标 click 不重复处理', () => {
    const onSelect = vi.fn()
    render(
      <Histogram
        buckets={[{ day: '2026-12-03', info: 1, warning: 0, error: 0 }]}
        onSelect={onSelect}
      />,
    )
    const button = screen.getByRole('button')
    fireEvent.click(button, { detail: 0 })
    expect(onSelect).toHaveBeenCalledTimes(1)
    fireEvent.click(button, { detail: 1 })
    expect(onSelect).toHaveBeenCalledTimes(1)
    expect(screen.getByRole('group')).toBeTruthy()
  })

  it.each([1, 2])('非主按钮 %s 不改变选区', (button) => {
    const onSelect = vi.fn()
    render(
      <Histogram
        buckets={[{ day: '2026-12-03', info: 1, warning: 0, error: 0 }]}
        onSelect={onSelect}
      />,
    )
    const target = screen.getByRole('button')
    fireEvent.pointerDown(target, { button })
    fireEvent.pointerUp(target, { button })
    expect(onSelect).not.toHaveBeenCalled()
  })
})
