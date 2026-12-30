/**
 * 通过 Files SDK 保存分析产物和计划预览。
 *
 * 预览存储接口 -> 对象键 -> Files SDK
 */
import { Files, FilesError } from 'files-sdk'

import { ContractError } from '../../threads/docs/contracts'
import type { Dataset } from '../../threads/docs/dataset'
import { sha256, type PreviewStore } from './previewStore'

export default class FilesPreviewStore implements PreviewStore {
  private readonly writes = new Map<string, Promise<void>>()

  /** Creates a PreviewStore over the already-configured Files SDK provider. */
  constructor(
    private readonly files: Files,
    private readonly putIfAbsent?: (
      key: string,
      body: string,
      contentType: string,
    ) => Promise<boolean>,
  ) {}

  private async read(key: string) {
    try {
      return await (await this.files.download(key)).text()
    } catch (error) {
      if (error instanceof FilesError && error.code === 'NotFound') return null
      throw error
    }
  }

  async getManifest(instanceId: string) {
    return this.read(this.key(instanceId, 'manifest.json'))
  }

  async getBody(instanceId: string, bodyRef: string) {
    const body = await this.read(this.key(instanceId, bodyRef))
    return body === null ? null : (JSON.parse(body) as unknown)
  }

  async putBody(instanceId: string, bodyRef: string, body: string): Promise<void> {
    await this.putImmutableText(this.key(instanceId, bodyRef), body, 'application/json')
  }

  async putManifest(instanceId: string, dataset: Dataset) {
    const manifest = JSON.stringify(dataset)
    if (Buffer.byteLength(manifest) > 2 * 1024 * 1024)
      throw new ContractError('manifest', 'Dataset manifest too large.')
    await this.putImmutableText(this.key(instanceId, 'manifest.json'), manifest, 'application/json')
    return { manifest, datasetDigest: sha256(manifest) }
  }

  async putReview(jobId: string, planRevision: number, value: string): Promise<void> {
    if (
      !/^[a-f0-9-]{36}$/i.test(jobId) ||
      !Number.isSafeInteger(planRevision) ||
      planRevision < 1
    ) {
      throw new Error('Invalid Plan identity.')
    }
    await this.putImmutableText(
      `jobs/${jobId}/plans/${planRevision}.json`,
      value,
      'application/json',
    )
  }

  private key(instanceId: string, suffix: string): string {
    if (!/^import-[a-f0-9-]{36}-analyze-[1-9][0-9]*$/i.test(instanceId)) {
      throw new Error('Invalid analysis instance ID.')
    }
    if (suffix !== 'manifest.json' && !/^bodies\/[a-f0-9]{64}\.json$/.test(suffix)) {
      throw new Error('Invalid Dataset reference.')
    }
    return `${instanceId}/dataset/${suffix}`
  }

  private async putImmutableText(key: string, body: string, contentType: string): Promise<void> {
    const previous = this.writes.get(key) ?? Promise.resolve()
    const write = previous
      .catch(() => undefined)
      .then(() => this.writeImmutableText(key, body, contentType))
    this.writes.set(key, write)
    try {
      await write
    } finally {
      if (this.writes.get(key) === write) this.writes.delete(key)
    }
  }

  private async writeImmutableText(key: string, body: string, contentType: string): Promise<void> {
    if (this.putIfAbsent) {
      if (await this.putIfAbsent(key, body, contentType)) return
      if ((await this.read(key)) !== body)
        throw new Error('Immutable Preview object changed: ' + key)
      return
    }
    if (await this.files.exists(key)) {
      const current = await (await this.files.download(key)).text()
      if (current !== body) throw new Error(`Immutable Preview object changed: ${key}`)
      return
    }
    try {
      await this.files.upload(key, body, { contentType })
    } catch (error) {
      if (!(error instanceof FilesError) || error.code !== 'Conflict') throw error
      const current = await (await this.files.download(key)).text()
      if (current !== body) throw new Error(`Immutable Preview object changed: ${key}`)
    }
  }
}
