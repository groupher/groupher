import { fireEvent, render, screen } from '@testing-library/react'
import { expect, it, vi } from 'vitest'

import type { TWorkspaceNode } from '../../Editor/SideTree/spec'
import NavigationSelection from './NavigationSelection'

vi.mock('~/hooks/useTrans', () => ({ default: () => ({ t: (key: string) => key }) }))
vi.mock('./salon/drawer', () => ({ default: () => ({}) }))

const nodes: TWorkspaceNode[] = [
  { nodeId: 'tab', type: 'TAB', title: 'Docs', index: 0, hidden: false, published: true },
  {
    nodeId: 'group',
    type: 'GROUP',
    title: 'Guide',
    parentNodeId: 'tab',
    index: 0,
    hidden: false,
    published: true,
  },
  {
    nodeId: 'page',
    type: 'PAGE',
    title: 'Intro',
    parentNodeId: 'group',
    index: 0,
    hidden: false,
    published: false,
  },
  {
    nodeId: 'pin',
    type: 'PIN',
    title: 'Start',
    parentNodeId: 'tab',
    index: 0,
    hidden: false,
    published: false,
    href: '/home/doc/1/start',
  },
  {
    nodeId: 'link',
    type: 'LINK',
    title: 'Reference',
    parentNodeId: 'group',
    index: 1,
    hidden: false,
    published: false,
    href: '/home/doc/2/reference',
  },
  {
    nodeId: 'published-pin',
    type: 'PIN',
    title: 'Public pin',
    parentNodeId: 'tab',
    index: 1,
    hidden: false,
    published: true,
  },
  {
    nodeId: 'published-link',
    type: 'LINK',
    title: 'Public link',
    parentNodeId: 'group',
    index: 3,
    hidden: true,
    published: true,
  },
  {
    nodeId: 'queued',
    type: 'LINK',
    title: 'Queued',
    parentNodeId: 'group',
    index: 2,
    hidden: false,
    published: false,
    href: '/queued',
  },
]

const props = {
  nodes,
  queuedNodeIds: ['queued'],
  blocked: false,
  onEnqueue: vi.fn(),
}

const submit = () => screen.getByRole('button', { name: 'dsb.doc.queue.enqueue_navigation' })

it('starts empty and submits only explicitly selected Pin and Link IDs without a draft article', () => {
  render(<NavigationSelection {...props} />)
  const choices = screen.getAllByRole('checkbox')
  expect(choices).toHaveLength(2)
  for (const choice of choices) expect(choice).not.toBeChecked()
  expect(submit()).toBeDisabled()
  fireEvent.click(screen.getByRole('checkbox', { name: /Reference/ }))
  fireEvent.click(submit())
  expect(props.onEnqueue).toHaveBeenCalledWith(['link'])
  fireEvent.click(screen.getByRole('checkbox', { name: /Start/ }))
  fireEvent.click(submit())
  expect(props.onEnqueue).toHaveBeenLastCalledWith(['pin', 'link'])
})

it('blocks submission while editing and clears choices when the reviewed revisions change', () => {
  const view = render(<NavigationSelection key='1:4' {...props} blocked />)
  expect(screen.getByRole('checkbox', { name: /Start/ })).toBeDisabled()
  view.rerender(<NavigationSelection key='1:4' {...props} />)
  fireEvent.click(screen.getByRole('checkbox', { name: /Start/ }))
  expect(submit()).toBeEnabled()
  view.rerender(<NavigationSelection key='2:5' {...props} />)
  expect(submit()).toBeDisabled()
})

it('excludes published and queued navigation even if a previously selected node becomes occupied', () => {
  const view = render(<NavigationSelection {...props} />)
  fireEvent.click(screen.getByRole('checkbox', { name: /Start/ }))
  expect(submit()).toBeEnabled()
  view.rerender(<NavigationSelection {...props} queuedNodeIds={['queued', 'pin']} />)
  expect(screen.queryByRole('checkbox', { name: /Start/ })).toBeNull()
  expect(screen.queryByRole('checkbox', { name: /Public/ })).toBeNull()
  expect(submit()).toBeDisabled()
})
