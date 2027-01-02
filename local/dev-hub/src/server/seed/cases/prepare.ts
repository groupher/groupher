import { SeedCaseError } from '../../local-test-error.ts'
import { runBusinessOperation } from '../graphql.ts'
import { measureSeed } from '../observation.ts'
import { themeSeedRoles } from './roles.ts'

export type ThemeSession = { login: string; accessToken: string; accessExpiresAt: string }
export type ThemeLogin = (alias: string, session: ThemeSession) => void

async function atPhase<T>(phase: SeedCaseError['phase'], operation: () => Promise<T>) {
  try {
    return await operation()
  } catch (error) {
    throw new SeedCaseError(phase, error)
  }
}

/** Compose public operations with the token of the user performing each step. */
export async function prepareCase(
  type: string,
  run: string,
  slug: string,
  phoenix: URL,
  local: (input: Record<string, unknown>) => Promise<any>,
  roles?: string,
  onLogin?: ThemeLogin,
) {
  const measure = <T>(phase: SeedCaseError['phase'], operation: () => Promise<T>) =>
    atPhase(phase, () => measureSeed(run, `phase.${phase}`, operation))
  const selectedRoles = themeSeedRoles(roles)
  const user = async (alias: string) => {
    const profile = await measure('create-user', () => local({ command: 'user.create', alias }))
    const session = await measure('login-user', async () => {
      const session = await local({ command: 'user.login', alias })
      if (type === 'case.theme-edit-permission' && onLogin) {
        if (
          profile?.alias !== alias ||
          typeof profile.login !== 'string' ||
          !profile.login ||
          session?.login !== profile.login
        )
          throw new Error('Invalid theme seed session identity')
        onLogin(alias, session)
      }
      return session
    })
    return { profile, token: session.accessToken }
  }
  const owner = await user('owner')
  await measure('grant-owner', () =>
    local({
      command: 'user.grant',
      alias: 'owner',
      scope: 'global',
      permissions: { 'community.create': true },
    }),
  )
  const community = await measure('create-community', () =>
    runBusinessOperation(
      'community.create',
      { run, owner: 'owner', slug },
      owner.token,
      phoenix,
      local,
    ),
  )
  const invite = async (
    name: string,
    key: string,
    permissions: Record<string, boolean>,
    accept: boolean,
  ) => {
    const subject = await user(name)
    const request = await measure('invite-admin', () =>
      runBusinessOperation(
        'admin.invite',
        { run, community: slug, by: 'owner', to: name, key, permissions },
        owner.token,
        phoenix,
        local,
      ),
    )
    if (!accept && request.status !== 'pending') throw new Error('local_test_case_state_conflict')
    const result = accept
      ? await measure('accept-admin', () =>
          runBusinessOperation(
            'admin.accept',
            { run, as: name, invite: key },
            subject.token,
            phoenix,
            local,
          ),
        )
      : request
    return { profile: subject.profile, result }
  }
  if (type === 'case.theme-edit-permission') {
    const prepared: Record<string, unknown> = { owner: owner.profile, community }
    for (const role of selectedRoles) {
      const subject = await invite(
        role,
        `case-${role}`,
        role === 'editor' ? { 'dashboard.theme.update': true } : {},
        true,
      )
      prepared[role] = subject.profile
      prepared[`${role}_invite`] = subject.result
    }
    return prepared
  }
  const invitee = await invite(
    'invitee',
    'case-invitation',
    { 'dashboard.theme.update': true },
    type === 'case.admin-invitation-accepted',
  )
  return { owner: owner.profile, community, invitee: invitee.profile, invitation: invitee.result }
}
