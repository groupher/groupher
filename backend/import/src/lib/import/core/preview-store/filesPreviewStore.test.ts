import { createHash } from 'node:crypto'
import fsPromises from 'node:fs/promises'
import os from 'node:os'
import path from 'node:path'

import { Files } from 'files-sdk'
import { fs } from 'files-sdk/fs'
import { afterEach, beforeEach, describe, expect, it } from 'vitest'

import type { Dataset } from '../../threads/docs/dataset'
import FilesPreviewStore from './filesPreviewStore'

describe('FilesPreviewStore', () => {
  let directory = ''
  let files: Files
  let store: FilesPreviewStore

  beforeEach(async () => {
    directory = await fsPromises.mkdtemp(path.join(os.tmpdir(), 'import-files-'))
    files = new Files({ adapter: fs({ root: directory }), prefix: 'import/previews' })
    store = new FilesPreviewStore(files)
  })

  afterEach(async () => {
    await fsPromises.rm(directory, { force: true, recursive: true })
  })

  const instanceId = 'import-d4ad6ae9-7c8c-43e6-8962-c9e6cb0ab79c-analyze-1'
  const dataset: Dataset = {
    schemaVersion: 2,
    source: {
      platform: 'github',
      branch: 'main',
      contentRoot: 'docs',
      repo: 'acme/docs',
      revision: 'a'.repeat(40),
    },
    codecVersion: 'plate-v1',
    parserVersion: 'github-v1',
    collections: [],
    contents: [],
    assets: [],
    diagnostics: [],
  }
  const bodyRef = 'bodies/' + 'a'.repeat(64) + '.json'
  it('returns the digest of the exact immutable manifest bytes', async () => {
    const receipt = await store.putManifest(instanceId, dataset)
    const bytes = await (await files.download(`${instanceId}/dataset/manifest.json`)).text()
    expect(receipt.manifest).toBe(bytes)
    expect(receipt.datasetDigest).toBe(createHash('sha256').update(bytes).digest('hex'))
    expect(await store.putManifest(instanceId, dataset)).toEqual(receipt)
    await expect(
      store.putManifest(instanceId, { ...dataset, parserVersion: 'other' }),
    ).rejects.toThrow()
  })

  it('isolates attempts and preserves the first immutable body under concurrent writes', async () => {
    const results = await Promise.allSettled([
      store.putBody(instanceId, bodyRef, '[1]'),
      store.putBody(instanceId, bodyRef, '[2]'),
    ])
    expect(results.map((result) => result.status)).toEqual(['fulfilled', 'rejected'])
    expect(await store.getBody(instanceId, bodyRef)).toEqual([1])
    expect(await store.getBody(instanceId.slice(0, -1) + '2', bodyRef)).toBeNull()
    await expect(store.putBody('../other', bodyRef, '[]')).rejects.toThrow()
    await expect(store.putBody(instanceId, '../other', '[]')).rejects.toThrow()
  })

  it('preserves each frozen Plan revision independently', async () => {
    const jobId = 'd4ad6ae9-7c8c-43e6-8962-c9e6cb0ab79c'
    await store.putReview(jobId, 1, '{"revision":1}')
    await store.putReview(jobId, 2, '{"revision":2}')
    await expect(store.putReview(jobId, 1, '{"revision":2}')).rejects.toThrow()
    expect(await (await files.download('jobs/' + jobId + '/plans/1.json')).text()).toBe(
      '{"revision":1}',
    )
  })
})
