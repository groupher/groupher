import { createServerFn } from '@tanstack/react-start'

/** Resolves the deployment's initial Workspace community without assuming a home row exists. */
export const loadDefaultCommunity = createServerFn({ method: 'GET' }).handler(
  () => process.env.WORKSPACE_DEFAULT_COMMUNITY?.trim() || 'home',
)
