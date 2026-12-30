import { GROUPHER_AUTH_CSRF_HEADER, GROUPHER_AUTH_CSRF_VALUE } from '@groupher/contracts/auth'
import { API_ROUTE } from '@groupher/route-contract'

export type Selection = {
  community: string
  collectionIds: string[]
  scope: 'public' | 'draft'
  format: 'native' | 'markdown'
  excludeExternal: boolean
}

type Summary = { code: string; count: number }

export type Preview = {
  token: string | null
  expiresAt: string
  scope: Selection['scope']
  format: Selection['format']
  collectionCount: number
  pageCount: number
  contentCount: number
  assetCount: number
  dependencies: Summary[]
  blockers: Summary[]
  losses: Summary[]
}

export class ExportError extends Error {}

async function post(path: string, input: object, signal: AbortSignal) {
  const response = await fetch(path, {
    method: 'POST',
    headers: {
      'content-type': 'application/json',
      [GROUPHER_AUTH_CSRF_HEADER]: GROUPHER_AUTH_CSRF_VALUE,
    },
    credentials: 'same-origin',
    cache: 'no-store',
    redirect: 'manual',
    body: JSON.stringify(input),
    signal,
  })
  if (response.type === 'opaqueredirect' || (response.status >= 300 && response.status < 400)) {
    throw new ExportError('export_unavailable')
  }
  if (response.status !== 200) {
    const failure = await response.json().catch(() => null)
    throw new ExportError(failure?.errorCode ?? 'export_unavailable')
  }
  return response
}

const count = (value: unknown) =>
  typeof value === 'number' && Number.isSafeInteger(value) && value >= 0
const summary = (items: unknown) =>
  Array.isArray(items) && items.every((item) => typeof item?.code === 'string' && count(item.count))

/** 校验集合范围并读取导出预览。存在阻断或未确认的外部依赖时，返回不含下载凭据的预览。 */
export async function prepareExport(input: Selection, signal: AbortSignal): Promise<Preview> {
  if (
    !input.collectionIds.length ||
    input.collectionIds.length > 300 ||
    new Set(input.collectionIds).size !== input.collectionIds.length
  ) {
    throw new ExportError('import_input_invalid')
  }
  const response = await post(API_ROUTE.DOCS_EXPORT_PREPARE, input, signal)
  const preview: Preview = await response.json()
  if (
    preview.scope !== input.scope ||
    preview.format !== input.format ||
    preview.collectionCount !== input.collectionIds.length ||
    !count(preview.pageCount) ||
    !count(preview.contentCount) ||
    !count(preview.assetCount) ||
    !summary(preview.dependencies) ||
    !summary(preview.blockers) ||
    !summary(preview.losses)
  )
    throw new ExportError('export_unavailable')

  if (preview.blockers.length || (preview.dependencies.length && !input.excludeExternal)) {
    return { ...preview, token: null }
  }
  if (
    typeof preview.token !== 'string' ||
    !preview.token ||
    !(Date.parse(preview.expiresAt) > Date.now())
  )
    throw new ExportError('export_expired')
  return preview
}

/** 使用未过期的预览凭据下载 ZIP，核对响应类型、文件名和大小后触发浏览器保存。 */
export async function downloadExport(community: string, preview: Preview, signal: AbortSignal) {
  if (!preview.token || preview.blockers.length) throw new ExportError('export_blocked')
  if (!(Date.parse(preview.expiresAt) > Date.now())) throw new ExportError('export_expired')
  const response = await post(
    API_ROUTE.DOCS_EXPORT_DOWNLOAD,
    { community, token: preview.token },
    signal,
  )
  const name = `docs-${preview.format}.zip`
  if (
    response.headers.get('content-type')?.split(';')[0] !== 'application/zip' ||
    response.headers.get('content-disposition') !== `attachment; filename="${name}"`
  )
    throw new ExportError('export_unavailable')

  const file = await response.blob()
  if (signal.aborted || !file.size || file.size > 50 * 1024 * 1024) {
    throw new ExportError('export_unavailable')
  }
  const href = URL.createObjectURL(file)
  const link = document.createElement('a')
  link.download = name
  link.href = href
  link.click()
  setTimeout(() => URL.revokeObjectURL(href), 0)
}
