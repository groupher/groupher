const uploadMimeTypes = new Set([
  'image/jpeg',
  'image/png',
  'image/webp',
  'image/gif',
  'application/pdf',
  'text/plain',
])

/** Transfers one prepared Blob using the capability bound to this submission command. */
export async function uploadWidgetFile(
  endpoint: URL,
  token: string,
  commandId: string,
  filename: string,
  blob: Blob,
): Promise<string> {
  const widgetId = endpoint.searchParams.get('widgetId')
  if (!widgetId || !blob.size || blob.size > 10 * 1024 * 1024)
    throw new Error('文件大小或安装信息无效。')
  const digest = await crypto.subtle.digest('SHA-256', await blob.arrayBuffer())
  const checksum = btoa(String.fromCharCode(...new Uint8Array(digest)))
  const mimeType = uploadMimeTypes.has(blob.type) ? blob.type : 'application/octet-stream'
  const intentUrl = new URL('/api/widgets/' + encodeURIComponent(widgetId) + '/uploads', endpoint)
  const intentResponse = await fetch(intentUrl, {
    method: 'POST',
    credentials: 'omit',
    referrerPolicy: 'origin',
    redirect: 'error',
    headers: { authorization: 'Bearer ' + token, 'content-type': 'application/json' },
    body: JSON.stringify({ commandId, filename, mimeType, size: blob.size, checksum }),
  })
  if (!intentResponse.ok) throw new Error('未取得文件上传凭据。')
  const { endpoint: hub, capability, uploadRef } = await intentResponse.json()
  const exchange = {
    method: 'POST',
    credentials: 'omit',
    referrerPolicy: 'origin',
    redirect: 'error',
    headers: { 'content-type': 'application/json' },
    body: JSON.stringify({ capability }),
  } as const
  const prepared = await fetch(new URL('/uploads', hub), exchange)
  if (!prepared.ok) throw new Error('文件上传暂不可用。')
  const {
    result: { upload },
  } = await prepared.json()
  const uploaded = await fetch(upload.url, {
    method: 'PUT',
    credentials: 'omit',
    referrerPolicy: 'origin',
    redirect: 'error',
    headers: upload.headers,
    body: blob,
  })
  if (!uploaded.ok) throw new Error('文件上传失败。')
  const confirmed = await fetch(
    new URL('/uploads/' + encodeURIComponent(uploadRef) + '/finalize', hub),
    exchange,
  )
  if (!confirmed.ok) throw new Error('文件上传尚未确认。')
  return uploadRef
}
