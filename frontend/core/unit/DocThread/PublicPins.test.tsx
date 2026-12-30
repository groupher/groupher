import { render, screen } from '@testing-library/react'
import { expect, it, vi } from 'vitest'

import Home from './Home'
import Shell from './Shell'

const tree = {
  tabs: [
    {
      id: 'tab',
      type: 'TAB' as const,
      groups: [],
      pins: [
        {
          id: 'pin',
          type: 'PIN' as const,
          title: 'Intro',
          href: '/home/doc?collection=cloud&node=intro#start',
        },
      ],
    },
  ],
}
vi.mock('./usePublicTree', () => ({ default: () => tree }))
vi.mock('./useLogic', () => ({ default: () => ({}) }))
vi.mock('./collection', () => ({
  useDocCollection: () => ({ selected: { slug: 'cloud' }, collections: [] }),
}))
vi.mock('~/stores/community/hooks', () => ({ default: () => ({ slug: 'home' }) }))
vi.mock('@tanstack/react-router', () => ({
  useLocation: () => ({ pathname: '/home/doc/1/intro' }),
}))
vi.mock('@groupher/use-mobile-detect-hook', () => ({ default: () => ({ isMobile: false }) }))
vi.mock('~/platform', () => ({ Link: 'a' }))
vi.mock('~/render/MarkerRender', () => ({ default: () => null }))
vi.mock('~/unit/DocCovers', () => ({ default: () => null }))
vi.mock('~/unit/FaqList', () => ({ default: () => null }))
vi.mock('~/ui/ArticleToc', () => ({ default: () => null }))
vi.mock('./Tabs', () => ({ default: () => null }))
vi.mock('./TreeToc', () => ({ default: () => null }))
vi.mock('./Tree/Toolbar', () => ({ default: () => null }))
vi.mock('./salon', () => ({ default: () => ({}) }))
vi.mock('./Shell/salon', () => ({ default: () => ({}) }))
vi.mock('./Tree/salon', () => ({ default: () => ({}) }))
vi.mock('./Tree/salon/item', () => ({ default: () => ({}) }))

it.each([
  ['home', <Home key='home' />],
  [
    'article',
    <Shell key='article' tree={tree}>
      Article
    </Shell>,
  ],
] as const)('renders a clickable pin even without groups on %s', (_, view) => {
  render(view)
  expect(screen.getByRole('link', { name: 'Intro' })).toHaveAttribute(
    'href',
    tree.tabs[0].pins[0].href,
  )
})
