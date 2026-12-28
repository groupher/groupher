import type { Annotation, PageContext } from './types'

const MAX_KEY = 200
const MAX_TEXT = 500

export type NormalizedContext = {
  context: PageContext | null
  reason?: string
}

function text(value: unknown, max = MAX_TEXT): string | undefined {
  if (value === undefined) return undefined
  if (typeof value !== 'string') throw new Error('must be a string')
  const trimmed = value.trim()
  if (!trimmed) return undefined
  return trimmed.slice(0, max)
}

function optionalString(value: unknown, max = MAX_TEXT): string | undefined {
  if (value === undefined || value === null) return undefined
  return text(value, max)
}

/**
 * Converts the host command payload into a context. Identity keys are all or
 * nothing: pageKey is required whenever any subject/state key is present.
 * A title/url-only update is a valid "clear identity" command.
 */
export function normalizePageContext(input: unknown): NormalizedContext {
  if (input === undefined || input === null) {
    return { context: null, reason: 'empty context' }
  }
  if (typeof input !== 'object' || Array.isArray(input)) {
    return { context: null, reason: 'context must be an object' }
  }

  const raw = input as Record<string, unknown>
  try {
    const title = optionalString(raw.title)
    const url = optionalString(raw.url)
    const pageKey = optionalString(raw.pageKey, MAX_KEY)
    const businessObjectKey = optionalString(raw.businessObjectKey, MAX_KEY)
    const stateKey = optionalString(raw.stateKey, MAX_KEY)

    if (url) {
      const parsed = new URL(url)
      if (parsed.protocol !== 'http:' && parsed.protocol !== 'https:') {
        return { context: null, reason: 'url must be http(s)' }
      }
    }

    const hasIdentity = Boolean(pageKey || businessObjectKey || stateKey)
    if (hasIdentity && !pageKey) {
      return { context: null, reason: 'pageKey is required for identity updates' }
    }

    if (!pageKey) {
      return { context: title || url ? { title, url } : null }
    }

    return {
      context: {
        title,
        url,
        pageKey,
        ...(businessObjectKey ? { businessObjectKey } : {}),
        ...(stateKey ? { stateKey } : {}),
      },
    }
  } catch (error) {
    return {
      context: null,
      reason: error instanceof Error ? error.message : 'invalid context',
    }
  }
}

/** 从目标所在的宿主元素读取页面、业务对象及状态键。 */
export function domContextFor(
  target: Element,
): Pick<PageContext, 'businessObjectKey' | 'stateKey'> {
  const object = target.closest('[data-groupher-object-key]')
  const state = target.closest('[data-groupher-state-key]')
  const businessObjectKey = object?.getAttribute('data-groupher-object-key')?.trim()
  const stateKey = state?.getAttribute('data-groupher-state-key')?.trim()
  return {
    ...(businessObjectKey ? { businessObjectKey } : {}),
    ...(stateKey ? { stateKey } : {}),
  }
}

/** 合并宿主提供的页面身份与选中元素所在对象的身份。 */
export function mergeContext(base: PageContext | null, target: Element): PageContext | null {
  if (!base) return null
  const dom = domContextFor(target)
  return {
    ...base,
    ...(dom.businessObjectKey ? { businessObjectKey: dom.businessObjectKey } : {}),
    ...(dom.stateKey ? { stateKey: dom.stateKey } : {}),
  }
}

/** 判断标注是否属于当前 origin、页面及业务对象状态。 */
export function annotationMatches(
  annotation: Annotation,
  context: PageContext | null,
  origin: string,
): boolean {
  if (!context?.pageKey) return false
  if (annotation.identity.origin !== origin) return false
  if (annotation.identity.pageKey !== context.pageKey) return false
  if (annotation.identity.scope) {
    return (
      annotation.identity.hostObjectKey === context.businessObjectKey &&
      annotation.identity.hostStateKey === context.stateKey
    )
  }
  if (annotation.identity.businessObjectKey !== context.businessObjectKey) return false
  if (annotation.identity.stateKey !== context.stateKey) return false
  return true
}
