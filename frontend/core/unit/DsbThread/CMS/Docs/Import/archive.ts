import { API_ROUTE } from '@groupher/route-contract'

import type { TImportSource } from './spec'

export type ArchiveSource = Extract<TImportSource, { platform: 'archive' }>

/** 按社区公开引用上传原始 ZIP。仅在来源键、归档引用和有效期均匹配时返回发起任务所需的来源。 */
export async function uploadArchive(
  communityRef: string | undefined,
  sourceKey: string,
  file: File,
  signal: AbortSignal,
): Promise<ArchiveSource> {
  if (
    !communityRef ||
    !/^cm_[0-9a-f]{32}$/.test(communityRef) ||
    !sourceKey ||
    !file.size ||
    file.size > 50 * 1024 * 1024
  ) {
    throw new Error('INVALID_IMPORT_ARCHIVE')
  }
  const params = new URLSearchParams({ communityRef, sourceKey })
  const response = await fetch(API_ROUTE.DOCS_IMPORT_ARCHIVES + '?' + params, {
    method: 'POST',
    body: file,
    headers: { 'content-type': 'application/zip' },
    credentials: 'same-origin',
    cache: 'no-store',
    signal,
  })
  if (!response.ok) throw new Error('IMPORT_UPLOAD_FAILED')
  const { source, expiresAt } = await response.json()
  if (
    source?.platform !== 'archive' ||
    source.sourceKey !== sourceKey ||
    !/^import\/uploads\/[a-f0-9-]{36}\.zip$/i.test(source.artifactRef) ||
    !(Date.parse(expiresAt) > Date.now())
  )
    throw new Error('INVALID_IMPORT_UPLOAD_RECEIPT')
  return { platform: 'archive', sourceKey, artifactRef: source.artifactRef }
}
