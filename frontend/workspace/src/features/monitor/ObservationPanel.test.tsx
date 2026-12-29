import { fireEvent, render, screen, waitFor } from '@testing-library/react'
import { useState } from 'react'
import { expect, test, vi } from 'vitest'

import { makeStoreWrapper } from '~/hooks/__test__/makeStoreWrapper'

import ObservationPanel from './ObservationPanel'

vi.mock('~/hooks/useTrans', () => ({ default: () => ({ t: (key: string) => key, locale: 'en' }) }))
vi.mock('~/hooks/useDrawerOffset', () => ({ default: () => ({}) }))
vi.mock('~/hooks/usePageLock', () => ({
  default: () => ({ lockPageOnce: vi.fn(), unlockPageOnce: vi.fn() }),
}))
vi.mock('~/ui/Drawer/salon', () => ({ default: () => ({}), cn: () => '' }))
vi.mock('~/ui/Buttons/CopyButton', () => ({
  default: ({ label }: { label: string }) => (
    <button type='button' aria-label={label}>
      copy
    </button>
  ),
}))

function Page() {
  const [open, setOpen] = useState(false)
  return (
    <>
      <button type='button' onClick={() => setOpen(true)}>
        Open record
      </button>
      {open && (
        <ObservationPanel title='Actual deferred Portal' onClose={() => setOpen(false)}>
          <button type='button'>Last action</button>
        </ObservationPanel>
      )}
    </>
  )
}

test('真实延迟Portal挂载后进入Drawer焦点，Tab闭环且关闭恢复原按钮', async () => {
  const view = render(<Page />, { wrapper: makeStoreWrapper() })
  const opener = screen.getByRole('button', { name: 'Open record' })
  opener.focus()
  fireEvent.click(opener)
  const dialog = await screen.findByRole('dialog', { name: 'Actual deferred Portal' })
  await waitFor(() => expect(document.activeElement).toBe(dialog))
  expect(view.container.inert).toBe(true)
  const last = screen.getByRole('button', { name: 'Last action' })
  last.focus()
  fireEvent.keyDown(dialog, { key: 'Tab' })
  expect(document.activeElement).toBe(screen.getByRole('button', { name: 'monitor.copyLink' }))
  fireEvent.keyDown(dialog, { key: 'Tab', shiftKey: true })
  expect(document.activeElement).toBe(last)
  fireEvent.keyDown(dialog, { key: 'Escape' })
  await waitFor(() => expect(screen.queryByRole('dialog')).toBeNull())
  await waitFor(() => expect(document.activeElement).toBe(opener))
  expect(view.container.inert).toBe(false)
})
