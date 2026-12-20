import {
  GATE_PERMISSION,
  type TGateAction,
  type TGatePermissionScope,
  type TGateThread,
} from '@groupher/contracts/gate'

export type TGlobalGateContext = {
  scope?: 'global'
  community?: never
  thread?: never
  article?: never
}
export type TCommunityGateContext = {
  scope: 'community'
  community: string
  thread?: TGateThread
  article?: never
}
export type TArticleGateContext = {
  scope: 'article'
  thread?: TGateThread
  community?: string
  article: { permissions: Partial<Record<TGateAction, boolean>> }
}
export type TGateContext = TGlobalGateContext | TCommunityGateContext | TArticleGateContext

export type TGlobalFacts = { isRoot: boolean; permissions: readonly string[] }
export type TCommunityFacts = { isLord: boolean; permissions: readonly string[] }

const contextScope = (context: TGateContext): TGatePermissionScope => context.scope ?? 'global'
const passportAction = (action: TGateAction): string => action.replaceAll('.', '_').toUpperCase()

const directlyGranted = (
  global: TGlobalFacts | undefined,
  community: TCommunityFacts | null | undefined,
  action: TGateAction,
  scope: TGatePermissionScope,
  context: TGateContext,
): boolean => {
  if (scope !== contextScope(context)) return false

  if (scope === 'global') {
    return global?.isRoot === true || global?.permissions.includes(passportAction(action)) === true
  }

  if (scope === 'community') {
    if (context.scope !== 'community') return false
    return (
      global?.isRoot === true ||
      community?.isLord === true ||
      community?.permissions.includes(passportAction(action)) === true
    )
  }

  return context.scope === 'article' && context.article.permissions[action] === true
}

/** 根据全局、社区及资源授权事实判断当前动作及其依赖。 */
export const granted = (
  global: TGlobalFacts | undefined,
  community: TCommunityFacts | null | undefined,
  action: TGateAction,
  context: TGateContext,
): boolean => {
  const metadata = GATE_PERMISSION[action]
  if (!metadata || metadata.scope !== contextScope(context)) return false

  const threadRequirements = Object.keys(metadata.requires_thread).length > 0
  if (threadRequirements && !context.thread) return false

  if (!directlyGranted(global, community, action, metadata.scope, context)) return false

  const required = [
    ...metadata.requires,
    ...(context.thread ? (metadata.requires_thread[context.thread] ?? []) : []),
  ]

  return required.every((requiredAction) => {
    const requiredMetadata = GATE_PERMISSION[requiredAction]
    return (
      requiredMetadata.scope === metadata.scope &&
      directlyGranted(global, community, requiredAction, requiredMetadata.scope, context)
    )
  })
}
