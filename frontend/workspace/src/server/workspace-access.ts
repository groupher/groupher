import { AUTH_ERROR } from '@groupher/contracts/auth'
import { createServerFn, createServerOnlyFn } from '@tanstack/react-start'
import { serializeGraphQLError } from '@workspace/utils/graphql-error'

import { granted } from '~/hooks/useGate/facts'
import {
  accessibleWorkspaceThreadEntry,
  canAccessWorkspaceDemoPath,
  canAccessWorkspacePath,
  defaultWorkspacePath,
} from '~/hooks/useGate/workspace-access'
import { currentCommunityGateFacts, workspaceAdmission } from '~/schemas/pages/passport'

import { accountFromSession } from './account'
import { fetchGraphQL, getAuthToken, hasSignedInHint, setPrivateCacheHeader } from './graphql'

type Input = { community: string; section: string; mode?: string }

const denied = () =>
  new Error(
    serializeGraphQLError(
      'You do not have permission to access this Workspace section.',
      AUTH_ERROR.PERMISSION_DENIED,
    ),
  )

/** 校验直接的受保护 Loader 调用与页面导航所需的统一 Workspace 权限。 */
export const checkWorkspaceAccess = createServerOnlyFn(async (data: Input) => {
  setPrivateCacheHeader()
  const token = getAuthToken()

  if (!token)
    throw new Error(
      serializeGraphQLError(
        'Sign in to access Workspace.',
        hasSignedInHint() ? AUTH_ERROR.TOKEN_MISSING : AUTH_ERROR.SESSION_MISSING,
      ),
    )

  const result = await fetchGraphQL(workspaceAdmission, { slug: data.community }, token)
  const ref = result.data?.community?.ref
  const login = result.data?.sessionState?.isValid && result.data.sessionState.user?.login
  if (!login)
    throw new Error(
      serializeGraphQLError('Sign in to access Workspace.', AUTH_ERROR.SESSION_MISSING),
    )
  if (!ref) throw denied()
  const account = accountFromSession(result.data?.sessionState)

  if (
    data.community === 'home' &&
    data.mode === 'demo' &&
    canAccessWorkspaceDemoPath(data.section)
  ) {
    return { defaultSection: 'overview', facts: null, threadEntry: undefined, account }
  }

  const global = result.data?.currentGlobalPassport
  const membershipResult = global?.isRoot
    ? null
    : await fetchGraphQL(currentCommunityGateFacts, { communityRef: ref }, token)
  const membership = membershipResult?.data?.currentCommunityAdmin
  const gate = {
    isRoot: global?.isRoot === true,
    isLord: membership?.isLord === true,
    isMember: membership != null,
    can: (action: Parameters<typeof granted>[2], context: Parameters<typeof granted>[3] = {}) =>
      granted(global, membership, action, context),
  }
  const defaultSection = defaultWorkspacePath(data.community, gate)
  const threadEntry = accessibleWorkspaceThreadEntry(data.section, data.community, gate)
  if (
    !defaultSection ||
    (data.section && !threadEntry && !canAccessWorkspacePath(data.section, data.community, gate))
  )
    throw denied()

  return {
    defaultSection,
    threadEntry,
    account,
    facts: {
      accountScope: `user:${encodeURIComponent(login)}`,
      global,
      membership: membership ?? null,
    },
  }
})

/** Resolves Viewer Passport before a matched Workspace route may start its loader. */
export const authorizeWorkspaceRoute = createServerFn({ method: 'GET', strict: false })
  .validator((data: Input) => {
    if (!data.community || typeof data.section !== 'string') throw denied()
    return data
  })
  .handler(({ data }) => checkWorkspaceAccess(data))
