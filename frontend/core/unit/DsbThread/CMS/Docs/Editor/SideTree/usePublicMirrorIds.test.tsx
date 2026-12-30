import { QueryClient, QueryClientProvider } from '@tanstack/react-query'
import { render, screen } from '@testing-library/react'
import type { ReactNode } from 'react'
import { describe, expect, it, vi } from 'vitest'

import S from '~/unit/DsbThread/schema/docs'

import { SIDE_TREE_NODE_TYPE as NODE } from './constant'
import SideTree from './index'
import type { TSideTreeController, TSideTreeGroup } from './spec'

const mocks = vi.hoisted(() => ({ request: vi.fn() }))
vi.mock('~/graphql/client', () => ({ browserGraphQLRequest: mocks.request }))
vi.mock('~/stores/account/hooks', () => ({ default: () => ({ accountScope: 'user:1' }) }))
vi.mock('~/stores/community/hooks', () => ({ default: () => ({ slug: 'home' }) }))
vi.mock('../collection', () => ({ default: () => 'collection-a' }))
vi.mock('~/hooks/useTrans', () => ({ default: () => ({ t: (key: string) => key }) }))

vi.mock('@formkit/auto-animate/react', () => ({ useAutoAnimate: () => [vi.fn()] }))
vi.mock('./useStickyViewportHeight', () => ({ default: () => null }))
vi.mock('./CoverWarningModal', () => ({ default: () => null }))
vi.mock('./MirrorPageModal', () => ({ default: () => null }))
vi.mock('./Toolbar', () => ({ default: () => null }))
vi.mock('./Footer', () => ({ default: () => null }))
vi.mock('./PinList', () => ({ default: () => null }))
vi.mock('./salon', () => ({
  default: () => ({}),
  SIDE_TREE_CLASS: { topLevelGroupList: '' },
}))
vi.mock('./Dnd/SideTreeDndContext', () => ({
  default: ({ groups, children }) => children({ columns: groups, target: null }),
}))
vi.mock('./Dnd/SortableSideTreeGroup', () => ({
  default: ({ children }: { children: ReactNode }) => children,
}))
vi.mock('./salon/group/file', () => ({ default: () => ({}) }))
vi.mock('~/ui/MarkerPicker', () => ({ default: () => null }))
vi.mock('./Group/ChildMenu', () => ({ default: () => null }))
vi.mock('./Group/InlineTitleInput', () => ({ default: () => null }))
vi.mock('./Group/HighlightTitle', () => ({ default: ({ text }) => <span>{text}</span> }))
vi.mock('./Group', async () => {
  const { default: File } = await import('./Group/File')
  return {
    default: ({ group }: { group: TSideTreeGroup }) =>
      group.pages.map((item) =>
        item.type === NODE.PAGE ? (
          <div key={item.id} data-testid={item.docId}>
            <File
              item={item}
              groupId={group.id}
              active={false}
              editingTarget={null}
              onActivate={vi.fn()}
              onRename={vi.fn()}
              onCancelEdit={vi.fn()}
              onEdit={vi.fn()}
              onAction={vi.fn()}
              onStyleChange={vi.fn()}
            />
          </div>
        ) : null,
      ),
  }
})

const groups: TSideTreeGroup[] = [
  {
    id: 'root',
    parentNodeId: 'tab',
    type: NODE.GROUP,
    title: 'Root',
    pages: [
      { id: 'one', type: NODE.PAGE, docId: 'private', workingCopyId: 'copy' },
      { id: 'two', type: NODE.PAGE, docId: 'ordinary', workingCopyId: 'other-copy' },
      { id: 'three', type: NODE.PAGE, docId: 'public', publishState: { published: true } },
      { id: 'local', type: NODE.PAGE },
      { id: 'link', type: NODE.LINK, href: '/help', title: 'Help' },
      {
        id: 'nested',
        parentNodeId: 'root',
        type: NODE.GROUP,
        title: 'Nested',
        expanded: false,
        pages: [
          { id: 'five', type: NODE.PAGE, docId: 'nested-only', workingCopyId: 'nested-copy' },
          { id: 'four', type: NODE.PAGE, docId: 'private', workingCopyId: 'copy' },
        ],
      },
    ],
  },
]

describe('SideTree public mirrors', () => {
  it('batches nested pages once and only labels public mirrors in a mixed list', async () => {
    mocks.request.mockResolvedValueOnce({
      docsImpact: {
        public: true,
        articleIds: ['public', 'private'],
        publicArticleIds: ['public'],
      },
    })
    const client = new QueryClient()
    const tree = (rows: TSideTreeGroup[]) => (
      <QueryClientProvider client={client}>
        <SideTree
          controller={
            { groups: rows, activeTabId: 'tab', pins: [] } as unknown as TSideTreeController
          }
          viewportLayoutKey='test'
        />
      </QueryClientProvider>
    )

    const view = render(tree([]))
    expect(mocks.request).not.toHaveBeenCalled()
    view.rerender(tree(groups))
    const label = await screen.findByText('dsb.doc.mirrored_public')
    expect(label).toHaveClass('text-red-500')
    expect(screen.getByTestId('public')).toContainElement(label)
    expect(screen.getByTestId('private')).not.toContainElement(label)
    expect(screen.getByTestId('ordinary')).not.toContainElement(label)
    expect(mocks.request).toHaveBeenCalledExactlyOnceWith(
      S.docsImpact,
      {
        community: 'home',
        collectionId: 'collection-a',
        articleIds: ['nested-only', 'ordinary', 'private', 'public'],
      },
      expect.objectContaining({ accountScope: 'user:1' }),
    )

    view.rerender(tree([]))
    expect(screen.queryByText('dsb.doc.mirrored_public')).not.toBeInTheDocument()
  })
})
