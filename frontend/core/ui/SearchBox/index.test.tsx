import { fireEvent, render, screen } from '@testing-library/react'
import { renderToString } from 'react-dom/server'
import { expect, it, vi } from 'vitest'

import SearchBox from './index'

vi.mock('@groupher/icons/site', () => ({ MagnifyingGlass: () => null }))
vi.mock('~/stores/account/hooks', () => ({ default: () => ({ accountScope: 'user:reader' }) }))
vi.mock('~/stores/community/hooks', () => ({ default: () => ({ ref: 'cm_ref', slug: 'xx' }) }))
vi.mock('./salon', () => ({ default: () => ({}) }))
vi.mock('~/ui/Modal', () => ({
  default: ({ children }: { children: React.ReactNode }) => children,
}))
vi.mock('./SearchResults', () => ({
  default: ({ community }: { community: string }) => <input type='search' aria-label={community} />,
}))

it('keeps the SSR trigger disabled and opens the current community after hydration', () => {
  expect(renderToString(<SearchBox />)).toContain('disabled=""')
  render(<SearchBox />)
  const trigger = screen.getByTestId('search-box')
  expect(trigger).toBeEnabled()
  fireEvent.click(trigger)
  expect(screen.getByRole('searchbox', { name: 'cm_ref' })).toBeVisible()
})
