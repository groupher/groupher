/**
 * 处理 Phoenix 提供的冻结导出包，按指定格式生成归档。
 * 导出请求 -> v2 包校验 -> 原生或 Markdown ZIP
 */
import { jsonResponse } from '@groupher/service/http'

import { decodeNativePackage, NativePackageError } from '../contracts/nativePackage'
import { fail } from '../contracts/nativePackageInput'
import { markdownFiles } from './markdown'
import { decodeRequest, readRequest } from './request'
import { zipFiles } from './zip'

/** 只接收 Phoenix 冻结后的 v2 包。该层不获取外部资源、不接触用户凭据。 */
export function buildDocExport(input: unknown): Uint8Array<ArrayBuffer> {
  const request = decodeRequest(input)
  const pkg = decodeNativePackage(request.files)
  if (request.format === 'markdown' && !request.losses.length) {
    fail('semantic', '缺少 Markdown 损失报告', 'losses')
  }
  const files = request.format === 'native' ? request.files : markdownFiles(pkg, request)
  return zipFiles(files)
}

/**
 * 仅供已通过服务鉴权的 /internal/import/export 调用。
 * 最终下载授权在 Phoenix 获得完整 ZIP 后执行，Worker 不返回下载 URL。
 */
export async function handleDocExport(request: Request): Promise<Response> {
  try {
    const input = await readRequest(request)
    const archive = buildDocExport(input)
    return new Response(archive, {
      headers: {
        'content-type': 'application/zip',
        'cache-control': 'private, no-store',
        'x-content-type-options': 'nosniff',
      },
    })
  } catch (error) {
    const invalid = error instanceof NativePackageError
    const status = invalid ? (error.stage === 'limit' ? 413 : 400) : 503
    const response = jsonResponse(
      {
        errorCode: invalid ? 'import_input_invalid' : 'export_unavailable',
        retryable: false,
      },
      status,
    )
    response.headers.set('cache-control', 'private, no-store')
    return response
  }
}
