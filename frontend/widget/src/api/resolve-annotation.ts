import type { Annotation, Screenshot } from '../annotations/types'

type PublishedItem = {
  id: string
  selected: boolean
  note: string
  origin: string | null
  anchor:
    | (Partial<Annotation['identity'] & Annotation['target']> &
        Pick<Annotation, 'point' | 'viewport' | 'scroll' | 'region'> & {
          type: 'point' | 'region'
          inner?: Screenshot['inner']
        })
    | null
  comment_inner_id: number | null
  author: { login?: string; nickname?: string; opaque_author_key?: string; number?: number }
  image_available: boolean
  locator: string | null
  speech_url: string
}

function request(
  endpoint: URL,
  payload: { ref: string; image?: true } | { postInnerId: number },
  signal: AbortSignal,
) {
  const id = endpoint.searchParams.get('widgetId') ?? ''
  const sameOrigin = endpoint.origin === location.origin
  const url = new URL('/api/widgets/' + encodeURIComponent(id) + '/locator', endpoint)
  if (sameOrigin) url.pathname += '/account'
  return fetch(url, {
    method: 'POST',
    credentials: sameOrigin ? 'same-origin' : 'omit',
    redirect: 'error',
    referrerPolicy: 'origin',
    headers: { 'content-type': 'application/json', ...(sameOrigin && { 'x-groupher-csrf': '1' }) },
    body: JSON.stringify(payload),
    signal,
  })
}

function fromItem(item: PublishedItem): Annotation {
  const anchor = item.anchor
  const author = item.author
  const name = author.number ? '匿名 ' + author.number : author.nickname || author.login || '匿名'
  const url = new URL(item.speech_url)
  const speechUrl = url.protocol === 'https:' || url.protocol === 'http:' ? url.href : undefined
  return {
    id: JSON.stringify([item.comment_inner_id, item.id]),
    draftId: '',
    schemaVersion: 1,
    kind: anchor?.type ?? 'point',
    note: item.note,
    author: {
      id: author.opaque_author_key ?? 'user:' + author.login,
      name,
      initials: author.number ? String(author.number) : name.slice(0, 1),
      color: '',
    },
    createdAt: '',
    devicePixelRatio: 1,
    identity: {
      origin: item.origin ?? '',
      pathname: anchor?.pathname,
      pageKey: anchor?.pageKey ?? '',
      scope: anchor?.scope,
      hostObjectKey: anchor?.hostObjectKey,
      hostStateKey: anchor?.hostStateKey,
      businessObjectKey: anchor?.businessObjectKey,
      stateKey: anchor?.stateKey,
    },
    target: {
      name: anchor?.name ?? '',
      selector: anchor?.selector ?? '',
      relativeSelector: anchor?.relativeSelector,
      boundaries: anchor?.boundaries,
    },
    viewport: anchor?.viewport ?? { left: 0, top: 0, width: 0, height: 0 },
    scroll: anchor?.scroll ?? { x: 0, y: 0 },
    point: anchor?.point,
    region: anchor?.region,
    screenshot: { status: 'removed', inner: anchor?.inner },
    speechUrl,
    imageRef: item.image_available ? (item.locator ?? undefined) : undefined,
  }
}

/** 从服务端读取当前读者可见的讨论标注与所选目标。 */
export async function resolveAnnotation(endpoint: URL, key: string | number, signal: AbortSignal) {
  const response = await request(
    endpoint,
    typeof key === 'string' ? { ref: key } : { postInnerId: key },
    signal,
  )
  if (!response.ok) throw new Error('标注不可读')
  const { items, post_inner_id }: { items: PublishedItem[]; post_inner_id: number } =
    await response.json()
  const target = items.find((item) => item.selected)
  if (
    typeof key === 'string' &&
    (!target || target.origin !== location.origin || target.anchor?.pathname !== location.pathname)
  ) {
    throw new Error('标注定位信息无效')
  }
  const annotations = items.map(fromItem)
  return {
    annotations,
    root: post_inner_id,
    selected: target ? annotations[items.indexOf(target)].id : undefined,
  }
}

/** 凭定位引用重新鉴权并解码该条标注的历史截图。 */
export async function resolveScreenshot(
  endpoint: URL,
  ref: string,
  signal: AbortSignal,
): Promise<Screenshot> {
  const image = await request(endpoint, { ref, image: true }, signal)
  if (!image.ok) throw new Error('截图不可读')
  const blob = await image.blob()
  const bitmap = await createImageBitmap(blob)
  const { width, height } = bitmap
  bitmap.close()
  const dataUrl = await new Promise<string>((resolve, reject) => {
    const reader = new FileReader()
    reader.onload = () => resolve(String(reader.result))
    reader.onerror = () => reject(reader.error)
    reader.readAsDataURL(blob)
  })
  return { status: 'ok', width, height, dataUrl }
}
