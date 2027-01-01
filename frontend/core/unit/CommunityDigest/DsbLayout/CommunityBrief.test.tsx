import { render, screen, within } from '@testing-library/react'
import type { ReactNode } from 'react'

import ClassicBrief from '../ClassicLayout/CommunityBrief'
import CommunityBrief from './CommunityBrief'

const state = vi.hoisted(() => ({
  homepage: undefined as string | null | undefined,
  canAccess: false,
}))

vi.mock('~/hooks/useHover', () => ({ default: () => [null, false] }))
vi.mock('~/unit/CommunityBrand', () => ({ default: () => null }))
vi.mock('../salon/classic_layout/community_brief', () => ({
  default: () => ({}),
  cn: (...values: string[]) => values.filter(Boolean).join(' '),
}))
vi.mock('~/unit/DsbThread/SideMenu/useWorkspaceMenuAccess', () => ({
  default: () => ({ canAccess: () => state.canAccess }),
}))
vi.mock('~/hooks/usePublicThreads', () => ({ default: () => [] }))
vi.mock('~/hooks/useLayout', () => ({ default: () => ({ brandLayout: 'text' }) }))
vi.mock('~/hooks/useTrans', () => ({ default: () => ({ t: (key: string) => key }) }))
vi.mock('~/stores/community/hooks', () => ({
  default: () => ({ title: 'Dev', slug: 'dev', logo: '' }),
}))
vi.mock('~/stores/dsb/hooks', () => ({ default: () => state }))
vi.mock('~/Img', () => ({ default: () => null }))
vi.mock('~/ui/ImgFallback', () => ({ default: () => null }))
vi.mock('~/ui/Tooltip', () => ({
  default: ({ children, content }: { children: ReactNode; content: ReactNode }) => (
    <>
      {children}
      {content}
    </>
  ),
}))
vi.mock('../salon/dashboard_layout/community_brief', () => ({
  default: () => ({}),
  cn: (...values: string[]) => values.filter(Boolean).join(' '),
}))

beforeEach(() => {
  state.homepage = undefined
  state.canAccess = false
})

it.each([undefined, null, '', '   '])(
  'keeps a new community menu usable without homepage %s',
  (value) => {
    state.homepage = value
    const classic = within(render(<ClassicBrief />).container)
    const workspace = within(render(<CommunityBrief />).container)
    expect(classic.queryByRole('link', { name: '返回官网' })).not.toBeInTheDocument()
    expect(classic.getByRole('link', { name: '社区主页' })).toHaveAttribute('href', '/dev')

    expect(
      workspace.queryByRole('link', { name: 'dsb.community_brief.back_home' }),
    ).not.toBeInTheDocument()
    expect(workspace.getByRole('link', { name: 'dsb.community_brief.github' })).toHaveAttribute(
      'href',
      'https://example.test/dev',
    )
  },
)

it('links to the configured homepage', () => {
  state.homepage = ' https://example.com '
  const classic = within(render(<ClassicBrief />).container)
  const workspace = within(render(<CommunityBrief />).container)
  expect(classic.getByRole('link', { name: '返回官网' })).toHaveAttribute(
    'href',
    'https://example.com',
  )

  expect(
    workspace.getByRole('link', { name: 'dsb.community_brief.new_community' }),
  ).toHaveAttribute('href', 'https://apply.example.test/apply')
  expect(workspace.getByRole('link', { name: 'dsb.community_brief.about' })).toHaveAttribute(
    'href',
    'https://example.test/dev/about',
  )
  expect(workspace.getByRole('link', { name: 'dsb.community_brief.back_home' })).toHaveAttribute(
    'href',
    'https://example.com',
  )
})

it('offers all communities only when authorized', () => {
  state.canAccess = false
  const { rerender } = render(<CommunityBrief />)
  expect(screen.queryByText('dsb.workspace.all_communities')).not.toBeInTheDocument()
  state.canAccess = true
  rerender(<CommunityBrief />)
  expect(screen.getByText('dsb.workspace.all_communities')).toBeInTheDocument()
})
