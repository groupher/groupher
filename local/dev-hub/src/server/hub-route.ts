import { access } from 'node:fs/promises'
import path from 'node:path'

import { readRegisteredState } from './environment-registry.ts'
import { HubUnavailableError, inspectHubRun } from './hub-health.ts'
import { resolveCheckout } from './worktree-identity.ts'

export type THubRoute = {
  origin: string
  instanceId: string
  mode: 'control-only' | 'full'
  role: 'primary' | 'secondary'
}

async function exists(file: string): Promise<boolean> {
  try {
    await access(file)
    return true
  } catch (error) {
    if ((error as NodeJS.ErrnoException).code === 'ENOENT') return false
    throw error
  }
}

const checkoutState = async (repoRoot: string, directory: string) => {
  const identity = await resolveCheckout(repoRoot)
  if (await exists(path.join(directory, 'primary.json'))) {
    return readRegisteredState(directory, identity)
  }
  if (await exists(path.join(directory, 'registry.json')))
    throw new Error('Primary identity is missing; registry recovery is required.')
  if (!identity.isMainWorktree)
    throw new Error(
      'Secondary checkout is not registered; initialize primary and register this checkout first.',
    )
  return null
}

/** Check ownership before preparing Portless, which can run before the primary Hub starts. */
export async function assertPortlessPreparation(
  repoRoot: string,
  directory: string,
): Promise<void> {
  const state = await checkoutState(repoRoot, directory)
  if (state?.run && state.run.phase !== 'running')
    throw new Error('The Hub for this checkout is still starting.')
  if (
    state?.run?.mode === 'control-only' ||
    (state?.environment.role === 'secondary' && !state.run)
  )
    throw new Error('Portless changes are unavailable in control-only mode.')
}

/** Find this checkout's registered Hub without claiming or creating an environment. */
export async function resolveHubRoute(
  repoRoot: string,
  directory: string,
  override?: string,
): Promise<THubRoute> {
  const state = await checkoutState(repoRoot, directory)
  if (!state?.run) throw new Error('No Hub is running for this checkout; use pnpm devhub up.')
  const { environment, run } = state
  const origin = `http://127.0.0.1:${run.port}`
  if (override && override !== origin)
    throw new Error('DEV_HUB_URL conflicts with the registered instance.')
  const health = await inspectHubRun(await resolveCheckout(repoRoot), environment, run)
  if (health.status !== 'running') throw new HubUnavailableError(health)
  return { origin, instanceId: run.instanceId, mode: run.mode, role: environment.role }
}
