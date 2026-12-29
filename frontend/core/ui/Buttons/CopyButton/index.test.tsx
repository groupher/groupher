import { fireEvent, render, screen, waitFor } from '@testing-library/react'
import { afterEach, expect, it, vi } from 'vitest'

import CopyButton from './index'

vi.mock('~/hooks/useTrans', () => ({ default: () => ({ t: (key: string) => key }) }))
vi.mock('../salon/copy_button', () => ({ default: () => ({}) }))
vi.mock('@groupher/icons/site', () => ({ Copy: () => <span>copy</span> }))
afterEach(() => vi.unstubAllGlobals())

it('copies the entire long ID and reports success only after the Clipboard API resolves', async () => {
  let finish: () => void = () => {}
  const writeText = vi.fn(
    () =>
      new Promise<void>((resolve) => {
        finish = resolve
      }),
  )
  vi.stubGlobal('navigator', { clipboard: { writeText } })
  const value = `monitor-v3-${'a'.repeat(115)}`
  const view = render(<CopyButton value={value} label='Copy Request ID' />)
  fireEvent.click(screen.getByRole('button', { name: 'Copy Request ID' }))
  expect(writeText).toHaveBeenCalledWith(value)
  expect(screen.queryByRole('status')).toBeNull()
  finish()
  await waitFor(() => expect(screen.getByRole('status').textContent).toBe('ui.copied'))
  view.unmount()
})

it('reports clipboard rejection without announcing copied', async () => {
  vi.stubGlobal('navigator', {
    clipboard: { writeText: vi.fn().mockRejectedValue(new Error('denied')) },
  })
  const view = render(<CopyButton value='203' label='Copy Decision ID' />)
  fireEvent.click(screen.getByRole('button', { name: 'Copy Decision ID' }))
  await waitFor(() => expect(screen.getByRole('status').textContent).toBe('ui.copyFailed'))
  expect(screen.queryByRole('button', { name: 'ui.copied' })).toBeNull()
  view.unmount()
})
