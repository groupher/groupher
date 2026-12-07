import { cleanup, fireEvent, render, screen } from '@testing-library/react'
import { afterEach, describe, expect, it, vi } from 'vitest'

import FilterInput from './FilterInput'
import { exclusiveEndDate, inclusiveEndDate } from './filters'

vi.mock('./salon', () => ({ default: () => ({ input: '' }) }))
vi.mock('~/hooks/useTrans', () => ({ default: () => ({ t: (key: string) => key }) }))
afterEach(cleanup)

describe('日志筛选提交与 UTC 结束日期', () => {
  it('不提交输入中的 UUID，完整值失焦后才提交', () => {
    const onCommit = vi.fn()
    render(<FilterInput uuid value='' onCommit={onCommit} />)
    const input = screen.getByRole('textbox')
    fireEvent.change(input, { target: { value: 'a' } })
    fireEvent.blur(input)
    expect(input.getAttribute('aria-invalid')).toBe('true')
    expect(onCommit).not.toHaveBeenCalled()
    const id = '12345678-1234-1234-1234-123456789abc'
    fireEvent.change(input, { target: { value: id } })
    expect(onCommit).not.toHaveBeenCalled()
    fireEvent.blur(input)
    expect(onCommit).toHaveBeenCalledExactlyOnceWith(id)
  })

  it('普通文本在 Enter 后提交，支持清空和外部导航更新', () => {
    const onCommit = vi.fn()
    const view = render(<FilterInput value='' onCommit={onCommit} />)
    const input = screen.getByRole('textbox')
    input.focus()
    fireEvent.change(input, { target: { value: ' alice ' } })
    expect(onCommit).not.toHaveBeenCalled()
    fireEvent.keyDown(input, { key: 'Enter' })
    expect(onCommit).toHaveBeenCalledWith('alice')
    view.rerender(<FilterInput value='bob' onCommit={onCommit} />)
    expect((input as HTMLInputElement).value).toBe('bob')
    fireEvent.change(input, { target: { value: '' } })
    fireEvent.blur(input)
    expect(onCommit).toHaveBeenLastCalledWith('')
  })

  it('结束日期包含选中整日，与柱状图的半开区间可往返', () => {
    expect(exclusiveEndDate('2026-12-03')).toBe('2026-12-04T00:00:00.000Z')
    expect(inclusiveEndDate('2026-12-04T00:00:00.000Z')).toBe('2026-12-03')
    expect(inclusiveEndDate('2026-12-04T12:00:00.000Z')).toBe('2026-12-04')
  })
})
