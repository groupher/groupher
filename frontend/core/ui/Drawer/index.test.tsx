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

it('keeps drawer content mounted while releasing background isolation for another dialog', async () => {
  const close = vi.fn()
  const drawer = (suspended: boolean) => (
    <Drawer show modal suspended={suspended} onClose={close}>
      <input aria-label='Draft' defaultValue='' />
    </Drawer>
  )
  const view = render(drawer(false))
  const draft = await screen.findByRole('textbox', { name: 'Draft' })
  fireEvent.change(draft, { target: { value: 'unsaved' } })

  view.rerender(drawer(true))
  expect(view.container.inert).toBe(false)
  expect(screen.queryByRole('textbox', { name: 'Draft' })).toBeNull()

  view.rerender(drawer(false))
  expect(view.container.inert).toBe(true)
  expect(screen.getByRole('textbox', { name: 'Draft' })).toBe(draft)
  expect(draft).toHaveValue('unsaved')
})
