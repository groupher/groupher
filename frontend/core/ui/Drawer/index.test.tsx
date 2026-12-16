import { act, fireEvent, render, screen, waitFor } from '@testing-library/react'
import { expect, it, vi } from 'vitest'

import Drawer from '.'

vi.mock('~/hooks/useDrawerOffset', () => ({ default: () => ({}) }))
vi.mock('~/hooks/usePageLock', () => {
  const lockPageOnce = vi.fn()
  const unlockPageOnce = vi.fn()
  return { default: () => ({ lockPageOnce, unlockPageOnce }) }
})
vi.mock('./salon', () => ({ default: () => ({}), cn: () => '' }))

it('isolates the background only while a modal drawer is mounted', async () => {
  const existing = document.createElement('div')
  const added = document.createElement('div')
  existing.inert = true
  document.body.append(existing)
  const close = vi.fn()
  const view = render(
    <Drawer show modal onClose={close}>
      <button type='button'>Drawer action</button>
    </Drawer>,
  )

  try {
    const action = await screen.findByRole('button', { name: 'Drawer action' })
    expect(view.container.inert).toBe(true)
    expect(
      action.closest('[data-drawer-scroll-container]')?.parentElement?.parentElement?.inert,
    ).not.toBe(true)
    act(() => document.body.append(added))
    await waitFor(() => expect(added.inert).toBe(true))
    fireEvent.click(screen.getByRole('presentation', { hidden: true }))
    expect(close).toHaveBeenCalledOnce()
  } finally {
    view.unmount()
    existing.remove()
    added.remove()
  }

  expect(view.container.inert).toBe(false)
  expect(added.inert).toBe(false)
  expect(existing.inert).toBe(true)
})
