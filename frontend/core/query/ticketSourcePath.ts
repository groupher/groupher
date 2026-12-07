import type { TicketSourceArticleThread, TicketSourcePathInput } from '~/graphql/generated/graphql'

const threads = {
  post: 'POST',
  blog: 'BLOG',
  changelog: 'CHANGELOG',
  doc: 'DOC',
  ticket: 'TICKET',
} as const satisfies Record<string, TicketSourceArticleThread>

const localNumber = (value?: string) =>
  value && /^[1-9]\d*$/.test(value) && Number(value) <= 2_147_483_647 ? Number(value) : null

/** 将同社区的文章链接或评论锚点转换为绑定命令的定位参数。 */
export function ticketSourcePath(
  value: string,
  community: string,
  origin: string,
): TicketSourcePathInput | null {
  let url: URL
  try {
    url = new URL(value, origin)
  } catch {
    return null
  }
  if (!['https:', 'http:'].includes(url.protocol)) return null
  const parts = url.pathname.split('/').filter(Boolean)
  if (parts[0] === community) parts.shift()
  else if (url.origin !== origin) return null
  const [segment, number] = parts
  if (!Object.hasOwn(threads, segment)) return null
  const parentThread = threads[segment as keyof typeof threads]
  if (parts.length !== (parentThread === 'DOC' ? 3 : 2)) return null
  const parentNumber = localNumber(number)
  if (!parentNumber) return null
  if (!url.hash) return { parentThread, parentNumber }
  const commentNumber = localNumber(/^#comment-(\d+)$/.exec(url.hash)?.[1])
  return commentNumber && parentThread !== 'TICKET'
    ? { parentThread, parentNumber, commentNumber }
    : null
}

/** 同一来源的公开链接只使用社区编号和评论编号。 */
export function ticketSourceHref(
  community: string,
  source: {
    parentThread: TicketSourceArticleThread
    parentNumber: number
    parentSlug: string | null
    commentNumber: number | null
  },
) {
  const base = `/${community}/${source.parentThread.toLowerCase()}/${source.parentNumber}`
  const path =
    source.parentThread === 'DOC'
      ? `${base}/${encodeURIComponent(source.parentSlug || 'doc')}`
      : base
  return source.commentNumber ? `${path}#comment-${source.commentNumber}` : path
}
