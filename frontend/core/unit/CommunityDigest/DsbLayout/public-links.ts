import { WORKSPACE_SITE_URL } from '~/config'
import { APPLY } from '~/const/route'

/** Opens the public Community site on the same Groupher environment as Workspace. */
export function workspaceCommunityHref(path: string): string {
  const url = new URL(WORKSPACE_SITE_URL)
  url.hostname = url.hostname.replace(/^ws\./, '')
  return new URL(path, url.origin).href
}

/** Apply has an independent production origin and the local Gateway entry. */
export function workspaceApplyHref(): string {
  const url = new URL(workspaceCommunityHref(APPLY))
  if (!url.hostname.endsWith('.localhost')) url.hostname = `apply.${url.hostname}`
  return url.href
}
