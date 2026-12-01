import { act, fireEvent, render, screen } from '@testing-library/react'
import { expect, it, vi } from 'vitest'

import { POST_CAT_MENU_ITEMS } from '~/const/menu'
import { toGTDLabelKey } from '~/fmt'

import CatSetting from './CatSetting'

const mutation = vi.hoisted(() => ({ fetching: false, save: vi.fn() }))
vi.mock('~/query/mutation/useArticleSettingMutation', () => ({
  default: () => [{ fetching: mutation.fetching }, mutation.save],
}))
vi.mock('~/hooks/useViewingArticle', () => ({
  default: () => ({
    article: { id: 'article', innerId: 1, community: { slug: 'home' }, meta: { thread: 'POST' } },
  }),
}))
vi.mock('~/hooks/useTrans', () => ({ default: () => ({ t: (key: string) => key }) }))
vi.mock('~/signal', () => ({ updateViewingArticle: vi.fn() }))
vi.mock('~/ui/Toaster', () => ({ toast: vi.fn() }))
vi.mock('./salon/cat_setting', () => ({ default: () => ({}), cn: () => '' }))
vi.mock('./Footer', () => ({
  default: ({ disabled, onConfirm }: { disabled: boolean; onConfirm: () => void }) => (
    <button type='button' disabled={disabled} onClick={onConfirm}>
      确认
    </button>
  ),
}))

it('locks category selection during a save and clears the dirty state on success', async () => {
  const cat = POST_CAT_MENU_ITEMS[0].key
  const response = Promise.withResolvers<{ data: { setPostCat: { cat: typeof cat } } }>()
  mutation.save.mockReturnValue(response.promise)
  const onBack = vi.fn()
  const { rerender } = render(<CatSetting onBack={onBack} />)
  const category = screen.getByRole('button', { name: toGTDLabelKey(cat) })
  const confirm = screen.getByRole('button', { name: '确认' })
  expect(confirm).toBeDisabled()
  fireEvent.click(category)
  expect(confirm).toBeEnabled()
  fireEvent.click(confirm)
  expect(mutation.save).toHaveBeenCalledWith(expect.objectContaining({ cat }))
  mutation.fetching = true
  rerender(<CatSetting onBack={onBack} />)
  expect(category).toBeDisabled()
  expect(confirm).toBeDisabled()
  await act(async () => response.resolve({ data: { setPostCat: { cat } } }))
  mutation.fetching = false
  rerender(<CatSetting onBack={onBack} />)
  expect(category).toBeEnabled()
  expect(confirm).toBeDisabled()
})
