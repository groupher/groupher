import { fireEvent, render, screen } from '@testing-library/react'

import {
  AVATAR_LAYOUT,
  BRAND_LAYOUT,
  CHANGELOG_LAYOUT,
  INLINE_TAG_LAYOUT,
  KANBAN_CARD_LAYOUT,
  POST_LAYOUT,
  TAG_LAYOUT,
} from '~/const/layout'

import { FIELD } from '../../constant'
import AvatarLayout from '../AvatarLayout'
import BrandLayout from '../BrandLayout'
import ChangelogLayout from '../ChangelogLayout'
import InlineTagLayout from '../InlineTagLayout'
import ItemCardLayout from '../KanbanLayout/ItemCardLayout'
import PostLayout from '../PostLayout'
import TagLayout from '../TagLayout'

const { edits, salon, kanban } = vi.hoisted(() => ({
  kanban: { full: false },
  edits: {
    avatar: vi.fn(),
    brand: vi.fn(),
    changelog: vi.fn(),
    kanban: vi.fn(),
    post: vi.fn(),
    tag: vi.fn(),
  },
  salon: () => ({
    default: () => ({ block: () => 'block', masonryBlock: () => 'masonry-block' }),
    cn: (...classes: Array<string | false | null | undefined>) => classes.filter(Boolean).join(' '),
  }),
}))

vi.mock('~/hooks/useTrans', () => ({ default: () => ({ t: (key: string) => key }) }))
vi.mock('~/stores/community/hooks', () => ({ default: () => ({ title: 'Groupher' }) }))
vi.mock('../../SectionLabel', () => ({ default: () => null }))
vi.mock('../../SavingBar', () => ({
  default: ({ field }: { field: string }) => <div data-testid='saving-bar'>{field}</div>,
}))
vi.mock('~/ui/CheckLabel', () => ({
  default: ({ title }: { title: string }) => <span>{title}</span>,
}))
vi.mock('../InlineTagLayout/TagItem', () => ({
  default: ({ tag }: { tag: { title: string } }) => <span>{tag.title}</span>,
}))

vi.mock('../AvatarLayout/salon', salon)
vi.mock('../BrandLayout/salon', salon)
vi.mock('../ChangelogLayout/salon', salon)
vi.mock('../InlineTagLayout/salon', salon)
vi.mock('../KanbanLayout/salon/item_card_layout', salon)
vi.mock('../PostLayout/salon', salon)
vi.mock('../TagLayout/salon', salon)

vi.mock('../../logic/useAvatar', () => ({
  default: () => ({ edit: edits.avatar, layout: AVATAR_LAYOUT.SQUARE, isTouched: false }),
}))
vi.mock('../../logic/useBrand', () => ({
  default: () => ({ edit: edits.brand, layout: BRAND_LAYOUT.BOTH, isTouched: false }),
}))
vi.mock('../../logic/useChangelog', () => ({
  default: () => ({ edit: edits.changelog, layout: CHANGELOG_LAYOUT.CLASSIC, isTouched: false }),
}))
vi.mock('../../logic/usePost', () => ({
  default: () => ({ edit: edits.post, layout: POST_LAYOUT.QUORA, isTouched: false }),
}))
vi.mock('../../logic/useKanban', () => ({
  default: () => ({
    edit: edits.kanban,
    kanbanCardLayout: kanban.full ? KANBAN_CARD_LAYOUT.FULL : KANBAN_CARD_LAYOUT.SIMPLE,
    isKanbanCardLayoutTouched: false,
  }),
}))
vi.mock('../../logic/useTags/useTagLayout', () => ({
  default: () => ({
    edit: edits.tag,
    tagLayout: TAG_LAYOUT.HASH,
    tagLayoutTouched: false,
    inlineTagLayout: INLINE_TAG_LAYOUT.MORANDI,
    inlineTagLayoutTouched: false,
  }),
}))

describe('Appearance layout selectors', () => {
  beforeEach(() => {
    for (const edit of Object.values(edits)) edit.mockClear()
    kanban.full = false
  })

  it.each([
    {
      Component: AvatarLayout,
      edit: edits.avatar,
      field: FIELD.AVATAR_LAYOUT,
      count: 2,
      index: 1,
      value: AVATAR_LAYOUT.CIRCLE,
    },
    {
      Component: BrandLayout,
      edit: edits.brand,
      field: FIELD.BRAND_LAYOUT,
      count: 3,
      index: 2,
      value: BRAND_LAYOUT.TEXT,
    },
    {
      Component: ChangelogLayout,
      edit: edits.changelog,
      field: FIELD.CHANGELOG_LAYOUT,
      count: 2,
      index: 1,
      value: CHANGELOG_LAYOUT.SIMPLE,
    },
    {
      Component: InlineTagLayout,
      edit: edits.tag,
      field: FIELD.INLINE_TAG_LAYOUT,
      count: 5,
      index: 3,
      value: INLINE_TAG_LAYOUT.BORDER,
    },
    {
      Component: ItemCardLayout,
      edit: edits.kanban,
      field: FIELD.KANBAN_CARD_LAYOUT,
      count: 2,
      index: 1,
      value: KANBAN_CARD_LAYOUT.FULL,
    },
    {
      Component: PostLayout,
      edit: edits.post,
      field: FIELD.POST_LAYOUT,
      count: 5,
      index: 4,
      value: POST_LAYOUT.COVER,
    },
    {
      Component: TagLayout,
      edit: edits.tag,
      field: FIELD.TAG_LAYOUT,
      count: 3,
      index: 1,
      value: TAG_LAYOUT.DOT,
    },
  ])(
    '$field shows the current layout and edits the selected option',
    ({ Component, edit, field, count, index, value }) => {
      const { rerender } = render(<Component />)

      const buttons = screen.getAllByRole('button')
      expect(buttons).toHaveLength(count)
      for (const [position, button] of buttons.entries()) {
        expect(button).toHaveAttribute('type', 'button')
        expect(button).toHaveAttribute('aria-pressed', String(position === 0))
      }
      expect(screen.getByTestId('saving-bar')).toHaveTextContent(field)
      if (field === FIELD.BRAND_LAYOUT) expect(screen.getAllByText('Groupher')).toHaveLength(2)
      if (field === FIELD.TAG_LAYOUT) {
        expect(buttons[index]).toHaveAccessibleName('dsb.appearance.tag.option.dot')
      }

      fireEvent.click(buttons[index])
      expect(edit).toHaveBeenCalledExactlyOnceWith(value, field)

      if (field === FIELD.KANBAN_CARD_LAYOUT) {
        expect(buttons[index].firstElementChild).toHaveAttribute('data-state', 'idle')
        kanban.full = true
        rerender(<Component />)
        expect(buttons[index]).toHaveAttribute('aria-pressed', 'true')
        expect(buttons[index].firstElementChild).toHaveAttribute('data-state', 'active')
      }
    },
  )
})
