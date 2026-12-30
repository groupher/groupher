/**
 * 定义预览存储接口及摘要计算规则。
 *
 * 分析实例 -> 清单与正文 -> 冻结计划预览
 */
import { createHash } from 'node:crypto'

import type { Dataset } from '../../threads/docs/dataset'

export interface PreviewStore {
  getManifest(instanceId: string): Promise<string | null>
  getBody(instanceId: string, bodyRef: string): Promise<unknown | null>
  putManifest(
    instanceId: string,
    dataset: Dataset,
  ): Promise<{ manifest: string; datasetDigest: string }>
  putBody(instanceId: string, bodyRef: string, body: string): Promise<void>
  putReview(jobId: string, planRevision: number, value: string): Promise<void>
}

/** 对字符串的 UTF-8 字节或原始字节计算小写十六进制 SHA-256 摘要。 */
export const sha256 = (bytes: string | Uint8Array): string =>
  createHash('sha256').update(bytes).digest('hex')
