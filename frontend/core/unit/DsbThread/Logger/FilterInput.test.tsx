import { cleanup, fireEvent, render, screen } from '@testing-library/react'
import { afterEach, describe, expect, it, vi } from 'vitest'

import FilterInput from './FilterInput'
import { exclusiveEndDate, inclusiveEndDate, validateLogSearch } from './filters'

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

  it('非法 Job ID 保留草稿，不提交到路由；完整正整数才提交', () => {
    const onCommit = vi.fn()
    render(<FilterInput jobId value='' onCommit={onCommit} />)
    const input = screen.getByRole('textbox')
    for (const value of ['0', '2147483648', '-1', '1.5']) {
      fireEvent.change(input, { target: { value } })
      fireEvent.blur(input)
      expect(onCommit).not.toHaveBeenCalled()
    }
    fireEvent.change(input, { target: { value: '123' } })
    fireEvent.blur(input)
    expect(onCommit).toHaveBeenCalledWith('123')
  })

  it('结束日期包含选中整日，与柱状图的半开区间可往返', () => {
    expect(exclusiveEndDate('2026-12-03')).toBe('2026-12-04T00:00:00.000Z')
    expect(inclusiveEndDate('2026-12-04T00:00:00.000Z')).toBe('2026-12-03')
    expect(inclusiveEndDate('2026-12-04T12:00:00.000Z')).toBe('2026-12-04')
  })
  it('路由规范化数字 Job ID，拒绝非法维度并移除无效时间', () => {
    expect(validateLogSearch({ jobId: 12, before: 'invalid', level: 'info' })).toEqual({
      jobId: '12',
      level: 'info',
    })
    expect(validateLogSearch({ before: '2026-02-30T00:00:00Z' })).toEqual({})
    expect(validateLogSearch({ before: '2026-12-03T12:00:00.000Z' }).before).toBe(
      '2026-12-03T12:00:00.000Z',
    )
    for (const jobId of ['abc', '-1', '0', '1.5', '2147483648'])
      expect(() => validateLogSearch({ jobId })).toThrow()
    expect(() => validateLogSearch({ level: 'debug' })).toThrow()
    expect(() => validateLogSearch({ component: 'http' })).toThrow()
  })
  it('输入法组合中的 Enter 不失焦或提交，组合结束后可正常提交', () => {
    const onCommit = vi.fn()
    render(<FilterInput value='' onCommit={onCommit} />)
    const input = screen.getByRole('textbox')
    input.focus()
    fireEvent.change(input, { target: { value: '测试用户' } })
    fireEvent.keyDown(input, { key: 'Enter', isComposing: true })
    expect(document.activeElement).toBe(input)
    expect(onCommit).not.toHaveBeenCalled()
    fireEvent.keyDown(input, { key: 'Enter', isComposing: false })
    expect(onCommit).toHaveBeenCalledWith('测试用户')
  })
  it('超长文本保留无效草稿，缩短或清空后才提交', () => {
    const onCommit = vi.fn()
    render(<FilterInput value='' onCommit={onCommit} />)
    const input = screen.getByRole('textbox')
    fireEvent.change(input, { target: { value: 'a'.repeat(513) } })
    fireEvent.blur(input)
    expect(input.getAttribute('aria-invalid')).toBe('true')
    expect(input.getAttribute('title')).toBe('logger.invalidText')
    expect(onCommit).not.toHaveBeenCalled()
    fireEvent.change(input, { target: { value: 'a'.repeat(512) } })
    fireEvent.blur(input)
    expect(onCommit).toHaveBeenCalledWith('a'.repeat(512))
  })
  it('按 UTF-8 字节限制非 ASCII 草稿与路由值', () => {
    const onCommit = vi.fn()
    render(<FilterInput value='' onCommit={onCommit} />)
    const input = screen.getByRole('textbox')
    fireEvent.change(input, { target: { value: '测'.repeat(171) } })
    fireEvent.blur(input)
    expect(onCommit).not.toHaveBeenCalled()
    expect(input.getAttribute('aria-invalid')).toBe('true')
    const boundary = '测'.repeat(170) + 'ab'
    fireEvent.change(input, { target: { value: boundary } })
    fireEvent.blur(input)
    expect(onCommit).toHaveBeenCalledWith(boundary)
    expect(validateLogSearch({ login: boundary })).toEqual({ login: boundary })
    expect(() => validateLogSearch({ login: '测'.repeat(171) })).toThrow()
  })
})
