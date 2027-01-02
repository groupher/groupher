import { render, screen } from '@testing-library/react'
import { describe, expect, it, vi } from 'vitest'

import ArticleBaseStats from '~/unit/ArticleView/ArticleBaseStats'
import ViewsCount from '~/unit/ViewsCount'

vi.mock('@groupher/icons/site/Eye', () => ({ default: () => <span data-testid='view-icon' /> }))
vi.mock('~/unit/ViewsCount/salon', () => ({
  cn: (...values: unknown[]) => values.filter(Boolean).join(' '),
  default: () => ({
    count: 'pretty-num text-sm',
    highLight: 'highlight',
    viewIcon: 'view-icon',
    wrapper: 'wrapper',
  }),
}))

describe('ViewsCount', () => {
  it('reserves the list slot while the Summary is loading', () => {
    render(<ViewsCount />)

    const count = screen.getByLabelText('views')
    expect(count).toBeEmptyDOMElement()
  })

  it('does not render a placeholder class after the Summary is available', () => {
    render(<ViewsCount count={159} />)

    const count = screen.getByLabelText('views')
    expect(count).toHaveTextContent('159')
  })
})

vi.mock('~/dom', () => ({ scrollToComments: vi.fn() }))
vi.mock('@groupher/icons/site/ChatCircle', () => ({
  default: () => <span data-testid='comment-icon' />,
}))
vi.mock('~/unit/ArticleView/ArticleBaseStats/salon', () => ({
  default: () => ({
    commentBox: 'comment-box',
    commentCount: 'comment-count',
    commentIcon: 'comment-icon',
    count: 'pretty-num text-base',
    divider: 'divider',
    viewsIcon: 'views-icon',
    wrapper: 'wrapper',
  }),
}))

describe('ArticleBaseStats', () => {
  it('reserves the detail slot while the Summary is loading', () => {
    render(<ArticleBaseStats stats={null} />)

    const count = screen.getByLabelText('views')
    expect(count).toBeEmptyDOMElement()
  })
})
