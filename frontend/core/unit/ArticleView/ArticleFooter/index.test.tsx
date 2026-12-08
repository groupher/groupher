import { render, screen } from '@testing-library/react'
import { describe, expect, it, vi } from 'vitest'

import ArticleFooter from '.'

const state = vi.hoisted(() => ({
  stats: { participation: null as { count: number; coverageFrom: string } | null },
  footerTab: 'activities',
}))

vi.mock('~/query/ArticleQueryProvider', () => ({ useArticleQueryContext: () => state }))
vi.mock('~/hooks/useTrans', () => ({
  default: () => ({
    t: (_key: string, values: { count: number; date: string }) =>
      `自 ${values.date}（UTC）起，累计 ${values.count} 人参与互动`,
  }),
}))
vi.mock('./salon', () => ({ default: () => ({}) }))
vi.mock('~/ui/Switcher/Tabs', () => ({ default: () => null }))
vi.mock('~/unit/MentionsGraph', () => ({ default: () => null }))
vi.mock('./Members', () => ({ default: () => null }))
vi.mock('./Activities', () => ({ default: () => null }))

describe('public article participation', () => {
  it('shows a measured zero with the coverage instant and leaves an unmeasured count undisclosed', () => {
    state.stats.participation = null
    const { rerender } = render(<ArticleFooter />)
    expect(screen.queryByText(/人参与互动/)).not.toBeInTheDocument()
    state.stats.participation = { count: 0, coverageFrom: '2026-12-04T07:18:19Z' }
    rerender(<ArticleFooter />)
    expect(
      screen.getByText('自 2026-12-04 07:18:19（UTC）起，累计 0 人参与互动'),
    ).toBeInTheDocument()
  })
})
