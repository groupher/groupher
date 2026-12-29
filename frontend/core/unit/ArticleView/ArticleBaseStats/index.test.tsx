import { render, screen } from '@testing-library/react'
import { describe, expect, it, vi } from 'vitest'

import ArticleBaseStats from '.'

vi.mock('~/dom', () => ({ scrollToComments: vi.fn() }))
vi.mock('@groupher/icons/site/Eye', () => ({
  default: () => <span data-testid='view-icon' />,
}))
vi.mock('@groupher/icons/site/ChatCircle', () => ({
  default: () => <span data-testid='comment-icon' />,
}))
vi.mock('./salon', () => ({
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
    expect(count).toHaveClass('view-count-slot-detail')
    expect(count).toHaveClass('pretty-num')
    expect(count).toBeEmptyDOMElement()
  })
})
