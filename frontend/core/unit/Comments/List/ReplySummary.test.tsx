import { fireEvent, render, screen } from '@testing-library/react'
import { describe, expect, it, vi } from 'vitest'

import en from '~/lib/i18n/en/main'
import zh from '~/lib/i18n/zh/main'
import LocaleProvider from '~/stores/locale/provider'

import ReplySummary from './ReplySummary'

vi.mock('./salon/reply_summary', () => ({ default: () => ({}) }))
vi.mock('~/ui/TimeAgo', () => ({
  default: ({ datetime }: { datetime: string }) => <time dateTime={datetime}>{datetime}</time>,
}))
vi.mock('~/ui/Facepile', () => ({
  default: ({ users, limit }: { users: { login: string }[]; limit: number }) => (
    <span data-testid='members'>
      {users.slice(0, limit).map((user) => (
        <span key={user.login}>{user.login}</span>
      ))}
    </span>
  ),
}))

describe('reply summary', () => {
  it.each([
    {
      locale: 'en' as const,
      dictionary: en,
      count: '3 replies',
      last: 'Last reply',
      action: 'Expand replies',
    },
    {
      locale: 'zh' as const,
      dictionary: zh,
      count: '3 条回复',
      last: '最后回复',
      action: '展开回复',
    },
  ])(
    'shows four participants and opens reply history in $locale',
    ({ locale, dictionary, count, last, action }) => {
      const toggle = vi.fn()
      const users = Array.from({ length: 6 }, (_, index) => ({ login: `user-${index}` }))
      const summary = (replies: number) => (
        <LocaleProvider initData={{ locale, localeData: JSON.stringify(dictionary) }}>
          <ReplySummary
            participants={users}
            count={replies}
            lastReplyAt='2026-11-05T10:00:00Z'
            expanded={false}
            onToggle={toggle}
          />
        </LocaleProvider>
      )
      const { rerender } = render(summary(3))
      expect(screen.getByTestId('members').children).toHaveLength(4)
      expect(screen.getByText(count)).toBeInTheDocument()
      expect(screen.getByText(last, { exact: false })).toBeInTheDocument()
      expect(screen.getByText('2026-11-05T10:00:00Z')).toBeInTheDocument()
      const control = screen.getByRole('button', { name: `${count} · ${action}` })
      expect(control).toHaveAttribute('aria-expanded', 'false')
      fireEvent.click(control)
      expect(toggle).toHaveBeenCalledOnce()
      rerender(summary(12))
      expect(screen.getByText(count.replace('3', '12'))).toBeInTheDocument()
    },
  )

  it('keeps deleted reply history accessible when the effective reply count is zero', () => {
    render(
      <LocaleProvider initData={{ locale: 'en', localeData: JSON.stringify(en) }}>
        <ReplySummary participants={[]} count={0} lastReplyAt={null} expanded onToggle={() => {}} />
      </LocaleProvider>,
    )
    expect(screen.getByRole('button', { name: /View reply history/ })).toHaveAttribute(
      'aria-expanded',
      'true',
    )
    expect(screen.queryByText('Last reply', { exact: false })).not.toBeInTheDocument()
  })
})
