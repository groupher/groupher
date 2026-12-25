import { describe, expect, it, vi } from 'vitest'

import {
  hasWorkspacePendingEdits,
  registerBeforeDashboardBack,
  registerWorkspaceEdit,
  runBeforeDashboardBack,
} from './beforeBack'

describe('dashboard Back guard', () => {
  it('blocks navigation until the registered cleanup succeeds', async () => {
    const cleanup = vi.fn().mockResolvedValue(false)
    const unregister = registerBeforeDashboardBack(cleanup)

    await expect(runBeforeDashboardBack()).resolves.toBe(false)
    expect(cleanup).toHaveBeenCalledOnce()

    unregister()
    await expect(runBeforeDashboardBack()).resolves.toBe(true)
  })
})

it('confirms multiple dirty editors only once and leaves both intact on cancellation', async () => {
  const discard = vi.fn()
  const removeFirst = registerWorkspaceEdit({ dirty: () => true, busy: () => false, discard })
  const removeSecond = registerWorkspaceEdit({ dirty: () => true, busy: () => false, discard })
  const reject = vi.fn(() => false)
  const accept = vi.fn(() => true)
  try {
    expect(hasWorkspacePendingEdits()).toBe(true)
    await expect(runBeforeDashboardBack(reject)).resolves.toBe(false)
    expect(reject).toHaveBeenCalledOnce()
    expect(discard).not.toHaveBeenCalled()
    await expect(runBeforeDashboardBack(accept)).resolves.toBe(true)
    expect(accept).toHaveBeenCalledOnce()
    expect(discard).toHaveBeenCalledTimes(2)
  } finally {
    removeFirst()
    removeSecond()
  }
})

it('keeps the current editor when a save is still running or cleanup fails', async () => {
  const discard = vi.fn()
  const confirm = vi.fn(() => true)
  const removeBusy = registerWorkspaceEdit({ dirty: () => true, busy: () => true, discard })
  try {
    await expect(runBeforeDashboardBack(confirm)).resolves.toBe(false)
    expect(confirm).not.toHaveBeenCalled()
  } finally {
    removeBusy()
  }
  const removeEdit = registerWorkspaceEdit({ dirty: () => true, busy: () => false, discard })
  const removeCleanup = registerBeforeDashboardBack(async () => false)
  try {
    await expect(runBeforeDashboardBack(confirm)).resolves.toBe(false)
    expect(discard).not.toHaveBeenCalled()
  } finally {
    removeEdit()
    removeCleanup()
  }
})
