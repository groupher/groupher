import { runBusinessOperation } from '../graphql.ts'

/** Compose public operations with the token of the user performing each step. */
export async function prepareCase(
  kind: string,
  run: string,
  slug: string,
  phoenix: URL,
  local: (input: Record<string, unknown>) => Promise<any>,
) {
  const user = async (alias: string) => {
    const profile = await local({ command: 'user.create', alias })
    const session = await local({ command: 'user.login', alias })
    return { profile, token: session.accessToken }
  }
  const owner = await user('owner')
  await local({
    command: 'user.grant',
    alias: 'owner',
    scope: 'global',
    permissions: { 'community.create': true },
  })
  const community = await runBusinessOperation(
    'community.create',
    { run, owner: 'owner', slug },
    owner.token,
    phoenix,
    local,
  )
  const invite = async (
    name: string,
    key: string,
    permissions: Record<string, boolean>,
    accept: boolean,
  ) => {
    const subject = await user(name)
    const request = await runBusinessOperation(
      'admin.invite',
      { run, community: slug, by: 'owner', to: name, key, permissions },
      owner.token,
      phoenix,
      local,
    )
    if (!accept && request.status !== 'pending') throw new Error('local_test_case_state_conflict')
    const result = accept
      ? await runBusinessOperation(
          'admin.accept',
          { run, as: name, invite: key },
          subject.token,
          phoenix,
          local,
        )
      : request
    return { profile: subject.profile, result }
  }
  if (kind === 'case.theme-edit-permission') {
    const editor = await invite('editor', 'case-editor', { 'dashboard.theme.update': true }, true)
    const limited = await invite('limited', 'case-limited', {}, true)
    return {
      owner: owner.profile,
      community,
      editor: editor.profile,
      limited: limited.profile,
      editor_invite: editor.result,
      limited_invite: limited.result,
    }
  }
  const invitee = await invite(
    'invitee',
    'case-invitation',
    { 'dashboard.theme.update': true },
    kind === 'case.admin-invitation-accepted',
  )
  return { owner: owner.profile, community, invitee: invitee.profile, invitation: invitee.result }
}
