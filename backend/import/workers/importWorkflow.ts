/**
 * 分析工作流固定来源修订并保留原始文件和数据集清单。
 *
 * 领取尝试 -> GitHub 归档或原生 ZIP -> R2 清单 -> Phoenix 完成回调
 */
import { Readable, Transform, Writable } from 'node:stream'
import { pipeline } from 'node:stream/promises'
import { createGunzip } from 'node:zlib'

import type { R2Bucket } from '@cloudflare/workers-types'
import { ARTIMENT_MAX_INPUT_BYTES } from '@groupher/publisher'
import { WorkflowEntrypoint, type WorkflowEvent, type WorkflowStep } from 'cloudflare:workers'
import { NonRetryableError } from 'cloudflare:workflows'
import tar from 'tar-stream'

import { ArchiveTrace, isTimeout } from '../src/lib/import/archiveDiagnostics'
import { DocsImportError } from '../src/lib/import/core/errors'
import { createR2PreviewStore } from '../src/lib/import/core/preview-store/cloudflare'
import { sha256 } from '../src/lib/import/core/preview-store/previewStore'
import type { Dispatch } from '../src/lib/import/core/workflowInstance'
import { isCandidateSourceFile } from '../src/lib/import/platforms/github/repo/workspace/candidateFilter'
import { isDocumentWithinRoot } from '../src/lib/import/threads/docs/analyzer/documentFile'
import { archiveDataset } from '../src/lib/import/threads/docs/archiveDataset'
import {
  ContractError,
  type TSourceFile,
  type TSourceWorkspace,
} from '../src/lib/import/threads/docs/contracts'
import type { Dataset } from '../src/lib/import/threads/docs/dataset'
import { githubDataset } from '../src/lib/import/threads/docs/githubDataset'
import {
  attemptFor,
  CallbackError,
  claimAttempt,
  completeAttempt,
  failAttempt,
  type DatasetReceipt,
  type GitHubSource,
  type Source,
} from '../src/lib/import/transport/phoenix/attempt'

type TArtifactRef = TSourceFile & { artifactRef: string }
type TExtractionStats = { expandedBytes: number; files: number; retainedBytes: number }

const ARCHIVE_LIMITS = {
  expandedBytes: 500 * 1024 * 1024,
  files: 5_000,
  // Worker 独立的原始文本保护，转换后仍须校验 Plate、BodyBag 和请求大小。
  documentBytes: ARTIMENT_MAX_INPUT_BYTES,
  pathBytes: 512,
  retainedBytes: 16 * 1024 * 1024,
  singleFileBytes: 10 * 1024 * 1024,
} as const

const MAX_COMPRESSED_ARCHIVE_BYTES = 50 * 1024 * 1024
const R2_MULTIPART_PART_BYTES = 5 * 1024 * 1024
const MAX_GITHUB_METADATA_BYTES = 1024 * 1024
const MAX_GITHUB_REDIRECTS = 3
const GITHUB_HOSTS = new Set(['api.github.com', 'codeload.github.com'])

const parsePublicGitHubRepo = (value: string) => {
  let url: URL
  try {
    url = new URL(value)
  } catch {
    throw new NonRetryableError('invalid_github_repository_url')
  }
  const segments = url.pathname.split('/').filter(Boolean)
  const owner = segments[0]
  const repo = segments[1]?.replace(/\.git$/, '')
  if (
    url.protocol !== 'https:' ||
    url.hostname !== 'github.com' ||
    url.port ||
    url.username ||
    url.password ||
    url.search ||
    url.hash ||
    segments.length !== 2 ||
    !owner ||
    !repo ||
    !/^[A-Za-z0-9](?:[A-Za-z0-9-]{0,37}[A-Za-z0-9])?$/.test(owner) ||
    !/^[A-Za-z0-9._-]{1,100}$/.test(repo)
  ) {
    throw new NonRetryableError('invalid_github_repository_url')
  }
  return { owner, repo, repoUrl: `https://github.com/${owner}/${repo}` }
}

const fetchGitHubResponse = async (initialUrl: string, accept: string) => {
  let url = new URL(initialUrl)
  for (let redirects = 0; redirects <= MAX_GITHUB_REDIRECTS; redirects += 1) {
    if (
      url.protocol !== 'https:' ||
      url.port ||
      url.username ||
      url.password ||
      !GITHUB_HOSTS.has(url.hostname)
    ) {
      throw new NonRetryableError('github_redirect_host_rejected')
    }
    const response = await fetch(url, {
      headers: { accept, 'user-agent': 'Groupher-Docs-Import' },
      redirect: 'manual',
      signal: AbortSignal.timeout(45_000),
    })
    if (![301, 302, 303, 307, 308].includes(response.status)) return response
    const location = response.headers.get('location')
    await response.body?.cancel()
    if (!location || redirects === MAX_GITHUB_REDIRECTS) {
      throw new NonRetryableError('github_redirect_limit_exceeded')
    }
    url = new URL(location, url)
  }
  throw new NonRetryableError('github_redirect_limit_exceeded')
}

const readBoundedJson = async (response: Response) => {
  const declared = Number(response.headers.get('content-length'))
  if (Number.isFinite(declared) && declared > MAX_GITHUB_METADATA_BYTES) {
    await response.body?.cancel()
    throw new NonRetryableError('github_metadata_too_large')
  }
  if (!response.ok) {
    await response.body?.cancel()
    if (response.status === 429 || response.status >= 500) {
      throw new Error(`github_metadata_http_${response.status}`)
    }
    throw new NonRetryableError(`github_metadata_http_${response.status}`)
  }
  if (!response.body) throw new NonRetryableError('github_metadata_body_missing')
  const reader = response.body.getReader()
  const chunks: Uint8Array[] = []
  let size = 0
  try {
    while (true) {
      const { done, value } = await reader.read()
      if (done) break
      size += value.byteLength
      if (size > MAX_GITHUB_METADATA_BYTES) throw new NonRetryableError('github_metadata_too_large')
      chunks.push(value)
    }
  } finally {
    reader.releaseLock()
  }
  const bytes = new Uint8Array(size)
  let offset = 0
  for (const chunk of chunks) {
    bytes.set(chunk, offset)
    offset += chunk.byteLength
  }
  return JSON.parse(new TextDecoder().decode(bytes)) as { sha?: unknown }
}

const resolveAndStoreGitHubArchive = async (
  input: GitHubSource,
  artifactRoot: string,
  bucket: R2Bucket,
) => {
  const repo = parsePublicGitHubRepo('https://github.com/' + input.repo)
  if (input.branch === '.' || input.branch === '..') {
    throw new NonRetryableError('invalid_github_branch')
  }
  const base = `https://api.github.com/repos/${encodeURIComponent(repo.owner)}/${encodeURIComponent(repo.repo)}`
  const commitResponse = await fetchGitHubResponse(
    `${base}/commits/${encodeURIComponent(input.branch)}`,
    'application/vnd.github+json',
  )
  const commitMetadata = await readBoundedJson(commitResponse)
  if (typeof commitMetadata.sha !== 'string' || !/^[a-f0-9]{40}$/i.test(commitMetadata.sha)) {
    throw new NonRetryableError('github_commit_sha_invalid')
  }
  const archive = await fetchGitHubResponse(
    `https://codeload.github.com/${encodeURIComponent(repo.owner)}/${encodeURIComponent(repo.repo)}/tar.gz/${commitMetadata.sha}`,
    'application/vnd.github+json',
  )
  if (!archive.ok) {
    await archive.body?.cancel()
    if (archive.status === 429 || archive.status >= 500) {
      throw new Error(`github_archive_http_${archive.status}`)
    }
    throw new NonRetryableError(`github_archive_http_${archive.status}`)
  }
  if (!archive.body) throw new NonRetryableError('github_archive_body_missing')
  const rawContentLength = archive.headers.get('content-length')
  const contentLength = rawContentLength === null ? undefined : Number(rawContentLength)
  if (
    contentLength !== undefined &&
    (!Number.isSafeInteger(contentLength) ||
      contentLength < 0 ||
      contentLength > MAX_COMPRESSED_ARCHIVE_BYTES)
  ) {
    await archive.body.cancel()
    throw new NonRetryableError('archive_compressed_limit_exceeded')
  }
  const archiveRef = `${artifactRoot}/source.tar.gz`
  await putUnknownLengthArchive(archiveRef, archive.body, contentLength, bucket)
  return {
    archiveRef,
    sourceCommit: commitMetadata.sha,
  }
}

const archivePath = (value: string): string | null => {
  const portable = value.replace(/\\/g, '/')
  if (
    !portable ||
    portable.startsWith('/') ||
    /^[A-Za-z]:\//.test(portable) ||
    portable.includes('\0') ||
    portable.split('/').includes('..')
  ) {
    throw new Error('unsafe_archive_entry')
  }
  const segments = portable.split('/').filter(Boolean)
  if (segments.some((segment) => segment === '.')) throw new Error('unsafe_archive_entry')
  if (segments.length <= 1) return null
  const path = segments.slice(1).join('/')
  if (new TextEncoder().encode(path).byteLength > ARCHIVE_LIMITS.pathBytes) {
    throw new Error('archive_path_limit_exceeded')
  }
  return path
}

const webChunks = async function* (stream: ReadableStream<Uint8Array>) {
  const reader = stream.getReader()
  try {
    while (true) {
      const chunk = await reader.read()
      if (chunk.done) return
      yield chunk.value
    }
  } finally {
    reader.releaseLock()
  }
}

const byteSink = (onBytes: (size: number) => void): Writable =>
  new Writable({
    write(chunk: Buffer, _encoding, callback) {
      try {
        onBytes(chunk.byteLength)
        callback()
      } catch (error) {
        callback(error as Error)
      }
    },
  })

const nodeReadableToWebStream = (readable: Readable): ReadableStream<Uint8Array> => {
  const iterator = readable[Symbol.asyncIterator]()
  return new ReadableStream<Uint8Array>({
    async pull(controller) {
      try {
        const chunk = await iterator.next()
        if (chunk.done) controller.close()
        else controller.enqueue(new Uint8Array(chunk.value))
      } catch (error) {
        controller.error(error)
      }
    },
    async cancel() {
      await iterator.return?.()
    },
  })
}

const extractArchiveToR2 = async (
  archive: ReadableStream<Uint8Array>,
  artifactRoot: string,
  env: Env,
  contentRoot: string,
): Promise<{ artifactRefs: TArtifactRef[]; stats: TExtractionStats }> => {
  const artifactRefs: TArtifactRef[] = []
  const paths = new Set<string>()
  const stats: TExtractionStats = { expandedBytes: 0, files: 0, retainedBytes: 0 }
  const extract = tar.extract()

  const countFile = () => {
    stats.files += 1
    if (stats.files > ARCHIVE_LIMITS.files) throw new Error('archive_file_limit_exceeded')
  }

  extract.on('entry', (rawHeader, entry, next) => {
    const header = rawHeader as { name: string; type: string; size: number }
    const processEntry = async () => {
      if (!Number.isSafeInteger(header.size) || header.size < 0) {
        throw new Error('invalid_archive_entry_size')
      }
      if (header.size > ARCHIVE_LIMITS.singleFileBytes) throw new Error('archive_single_file_limit')
      if (header.type === 'pax-header' || header.type === 'pax-global-header') {
        await pipeline(
          entry,
          byteSink(() => undefined),
        )
        return
      }
      const path = archivePath(header.name)
      if (header.type === 'symlink' || header.type === 'link') {
        countFile()
        await pipeline(
          entry,
          byteSink(() => undefined),
        )
        return
      }
      if (header.type !== 'file' && header.type !== 'directory') {
        throw new Error('unsafe_archive_entry')
      }

      if (header.type === 'directory' || !path) {
        await pipeline(
          entry,
          byteSink(() => undefined),
        )
        return
      }
      countFile()
      if (paths.has(path)) throw new Error('duplicate_archive_path')
      paths.add(path)
      const markdown = /\.mdx?$/i.test(path)
      const image =
        /\.png$/i.test(path) && (contentRoot === '.' || path.startsWith(contentRoot + '/'))
      const candidate =
        image ||
        (isCandidateSourceFile(path) && (!markdown || isDocumentWithinRoot(path, contentRoot)))
      const fileLimit =
        candidate && markdown ? ARCHIVE_LIMITS.documentBytes : ARCHIVE_LIMITS.singleFileBytes
      if (header.size > fileLimit) throw new Error('archive_document_limit_exceeded')
      if (candidate && stats.retainedBytes + header.size > ARCHIVE_LIMITS.retainedBytes) {
        throw new Error('archive_retained_limit')
      }

      let fileBytes = 0
      const countBytes = (size: number) => {
        fileBytes += size
        if (fileBytes > fileLimit) throw new Error('archive_single_file_limit')
      }

      if (!candidate) {
        await pipeline(entry, byteSink(countBytes))
        return
      }
      const counter = new Transform({
        transform(chunk: Buffer, _encoding, callback) {
          try {
            countBytes(chunk.byteLength)
            stats.retainedBytes += chunk.byteLength
            if (stats.retainedBytes > ARCHIVE_LIMITS.retainedBytes) {
              throw new Error('archive_retained_limit')
            }
            callback(null, chunk)
          } catch (error) {
            callback(error as Error)
          }
        },
      })
      const key = `${artifactRoot}/source/${path}`
      const nodeStream = entry.pipe(counter) as Readable
      const fixedLength = new FixedLengthStream(header.size)
      const persist = env.ARTIFACTS.put(key, fixedLength.readable, {
        httpMetadata: {
          contentType: image
            ? 'image/png'
            : markdown
              ? 'text/markdown; charset=utf-8'
              : 'text/plain',
        },
      })
      const stream = nodeReadableToWebStream(nodeStream).pipeTo(fixedLength.writable)
      await Promise.all([persist, stream])
      if (fileBytes !== header.size) throw new Error('invalid_archive_entry_size')
      artifactRefs.push({ artifactRef: key, path, sizeBytes: fileBytes })
    }

    void processEntry().then(
      () => next(),
      (error) => extract.destroy(error as Error),
    )
  })

  try {
    // 在 TAR 解析前计量完整解压流，包含目录、链接、PAX 元数据和填充。
    const expanded = new Transform({
      transform(chunk: Buffer, _encoding, callback) {
        stats.expandedBytes += chunk.byteLength
        if (stats.expandedBytes > ARCHIVE_LIMITS.expandedBytes) {
          callback(new Error('archive_expanded_limit'))
          return
        }
        callback(null, chunk)
      },
    })
    await pipeline(Readable.from(webChunks(archive)), createGunzip(), expanded, extract)
  } catch (error) {
    const message = error instanceof Error ? error.message : 'invalid_repository_archive'
    if (
      message.startsWith('archive_') ||
      message === 'unsafe_archive_entry' ||
      message === 'duplicate_archive_path' ||
      message === 'invalid_archive_entry_size'
    ) {
      throw new NonRetryableError(message)
    }
    throw new Error(message)
  }

  return { artifactRefs, stats }
}

type Env = {
  ARTIFACTS: R2Bucket
  IMPORT_COMPLETION_SECRET: string
}

const mergeChunks = (chunks: Uint8Array[], size: number): Uint8Array => {
  const merged = new Uint8Array(size)
  let offset = 0
  for (const chunk of chunks) {
    merged.set(chunk, offset)
    offset += chunk.byteLength
  }
  return merged
}

const putUnknownLengthArchive = async (
  key: string,
  body: ReadableStream<Uint8Array>,
  declaredBytes: number | undefined,
  bucket: R2Bucket,
): Promise<number> => {
  const upload = await bucket.createMultipartUpload(key, {
    httpMetadata: { contentType: 'application/gzip' },
  })
  const reader = body.getReader()
  const parts: R2UploadedPart[] = []
  let chunks: Uint8Array[] = []
  let pendingBytes = 0
  let totalBytes = 0

  const sendPart = async () => {
    const data = mergeChunks(chunks, pendingBytes)
    const part = await upload.uploadPart(parts.length + 1, data)
    parts.push(part)
    chunks = []
    pendingBytes = 0
  }

  try {
    while (true) {
      const { done, value } = await reader.read()
      if (done) break
      totalBytes += value.byteLength
      if (totalBytes > MAX_COMPRESSED_ARCHIVE_BYTES) {
        throw new NonRetryableError('archive_compressed_limit_exceeded')
      }

      let offset = 0
      while (offset < value.byteLength) {
        const remaining = R2_MULTIPART_PART_BYTES - pendingBytes
        const take = Math.min(remaining, value.byteLength - offset)
        chunks.push(value.subarray(offset, offset + take))
        pendingBytes += take
        offset += take
        if (pendingBytes === R2_MULTIPART_PART_BYTES) await sendPart()
      }
    }

    if (totalBytes === 0) throw new NonRetryableError('archive_body_empty')
    if (declaredBytes !== undefined && declaredBytes !== totalBytes) {
      throw new NonRetryableError('archive_content_length_mismatch')
    }
    if (pendingBytes > 0) await sendPart()
    await upload.complete(parts)
    console.log('[import] multipart upload complete', {
      bytes: totalBytes,
      parts: parts.length,
    })
    return totalBytes
  } catch (error) {
    await reader.cancel().catch(() => undefined)
    await upload.abort().catch(() => undefined)
    throw error
  } finally {
    reader.releaseLock()
  }
}

const callback = async <T>(action: () => Promise<T> | T): Promise<T> => {
  try {
    return await action()
  } catch (error) {
    if (error instanceof CallbackError && !error.retryable) {
      throw new NonRetryableError(error.code)
    }
    throw error
  }
}

/** 核对实例与阶段，在工作流步骤中领取尝试并返回授权来源。 */
export const claimWorkflow = async (
  event: WorkflowEvent<Dispatch>,
  step: WorkflowStep,
  phase: Dispatch['phase'],
) => {
  const attempt = await callback(() => attemptFor(event.payload, event.instanceId))
  if (attempt.phase !== phase) throw new NonRetryableError('import_input_invalid')
  const claim = await step.do('claim import attempt', async () => {
    const trace = new ArchiveTrace()
    trace.begin('claim')
    try {
      const result = await callback(() => claimAttempt(attempt, trace))
      trace.record('complete', 200)
      return result
    } catch (error) {
      trace.record(
        isTimeout(error)
          ? 'timeout'
          : error instanceof NonRetryableError
            ? 'denied'
            : 'service_error',
      )
      throw error
    }
  })
  if (!(Date.parse(claim.expiresAt) > Date.now()))
    throw new NonRetryableError('import_attempt_stale')
  return { attempt, source: claim.source }
}

export class ImportWorkflow extends WorkflowEntrypoint<Env, Dispatch> {
  async run(event: WorkflowEvent<Dispatch>, step: WorkflowStep): Promise<void> {
    const { attempt, source } = await claimWorkflow(event, step, 'analyze')
    let receipt: DatasetReceipt
    try {
      receipt = await this.analyze(source, attempt.instanceId, step)
    } catch (error) {
      const retryable =
        error instanceof DocsImportError
          ? error.retryable
          : !(error instanceof NonRetryableError || error instanceof ContractError)
      const code =
        error instanceof DocsImportError
          ? error.code
          : error instanceof NonRetryableError && error.message.startsWith('archive_')
            ? error.message
            : error instanceof ContractError
              ? 'import_input_invalid'
              : 'doc_import_workflow_failed'
      await step.do('record import failure', () =>
        callback(() => failAttempt(attempt, code, retryable)),
      )
      throw error
    }
    // A lost completion response must replay the same receipt, never report a false failure.
    await step.do('complete import attempt', () =>
      callback(() => completeAttempt(attempt, receipt, this.env.IMPORT_COMPLETION_SECRET)),
    )
  }

  private async analyze(
    input: Source,
    instanceId: string,
    step: WorkflowStep,
  ): Promise<DatasetReceipt> {
    const artifactRoot = `import/previews/${instanceId}`
    const store = createR2PreviewStore(this.env.ARTIFACTS)
    const persist = async (dataset: Dataset): Promise<DatasetReceipt> => ({
      datasetRef: `${artifactRoot}/dataset/manifest.json`,
      sourceRevision: dataset.source.revision,
      ...(await store.putManifest(instanceId, dataset)),
    })
    if (input.platform === 'archive') {
      return step.do('validate native archive and persist Dataset', async () =>
        persist(await archiveDataset(this.env.ARTIFACTS, store, instanceId, input)),
      )
    }
    const source = await step.do(
      'resolve and persist public GitHub archive',
      {
        retries: { limit: 1, delay: '1 second', backoff: 'constant' },
        timeout: '1 minute',
      },
      async () => {
        try {
          return await resolveAndStoreGitHubArchive(input, artifactRoot, this.env.ARTIFACTS)
        } catch (error) {
          console.warn('[import] GitHub source fetch failed', {
            message: error instanceof Error ? error.message : String(error),
          })
          throw error
        }
      },
    )
    const archiveRef = source.archiveRef

    const extraction = await step.do('stream archive files into R2', async () => {
      const archive = await this.env.ARTIFACTS.get(archiveRef)
      if (!archive) throw new Error(`Workflow archive was not found: ${archiveRef}`)
      const extracted = await extractArchiveToR2(
        archive.body,
        artifactRoot,
        this.env,
        input.contentRoot,
      )
      const artifactManifestRef = `${artifactRoot}/source-manifest.json`
      await this.env.ARTIFACTS.put(artifactManifestRef, JSON.stringify(extracted.artifactRefs), {
        httpMetadata: { contentType: 'application/json' },
      })
      return { artifactManifestRef, stats: extracted.stats }
    })

    const artifactRefs = await step.do('load bounded source manifest', async () => {
      const manifest = await this.env.ARTIFACTS.get(extraction.artifactManifestRef)
      if (!manifest) {
        throw new Error(`Workflow source manifest was not found: ${extraction.artifactManifestRef}`)
      }
      const refs = await manifest.json<TArtifactRef[]>()
      if (!Array.isArray(refs) || refs.length > ARCHIVE_LIMITS.files) {
        throw new NonRetryableError('github_source_file_limit_exceeded')
      }
      return refs
    })
    const referencesByPath = new Map(artifactRefs.map((item) => [item.path, item]))
    const workspace: TSourceWorkspace = {
      files: artifactRefs
        .map(({ path, sizeBytes }) => ({ path, sizeBytes }))
        .sort((left, right) => left.path.localeCompare(right.path)),
      revision: source.sourceCommit,
      readImage: async (path) => {
        const reference = referencesByPath.get(path)
        if (
          !reference ||
          !/\.png$/i.test(path) ||
          (input.contentRoot !== '.' && !path.startsWith(input.contentRoot + '/'))
        )
          return null
        const artifact = await this.env.ARTIFACTS.get(reference.artifactRef)
        if (!artifact) return null
        const bytes = new Uint8Array(await artifact.arrayBuffer())
        if (bytes.byteLength !== reference.sizeBytes)
          throw new ContractError('source', 'size mismatch')
        return bytes
      },
      readText: async (path) => {
        const reference = referencesByPath.get(path)
        if (!reference) throw new Error(`Workflow source file was not found: ${path}`)
        const artifact = await this.env.ARTIFACTS.get(reference.artifactRef)
        if (!artifact) throw new Error(`Workflow artifact was not found: ${reference.artifactRef}`)
        const bytes = await artifact.arrayBuffer()
        if (bytes.byteLength !== reference.sizeBytes)
          throw new ContractError('source', 'size mismatch')
        try {
          return new TextDecoder('utf-8', { fatal: true, ignoreBOM: true }).decode(bytes)
        } catch {
          throw new ContractError('source', 'invalid UTF-8')
        }
      },
    }
    return step.do('build GitHub Dataset', async () => {
      const dataset = await githubDataset(store, instanceId, input, workspace)
      for (const asset of dataset.assets) {
        const bytes = await workspace.readImage!(asset.path)
        if (!bytes || sha256(bytes) !== asset.digest)
          throw new ContractError('asset', 'digest mismatch')
        const key = artifactRoot + '/dataset/package/' + asset.path
        const saved = await this.env.ARTIFACTS.put(key, bytes, {
          onlyIf: { etagDoesNotMatch: '*' },
        })
        if (!saved) {
          const previous = await this.env.ARTIFACTS.get(key)
          if (!previous || sha256(new Uint8Array(await previous.arrayBuffer())) !== asset.digest) {
            throw new ContractError('asset', 'immutable source changed')
          }
        }
      }
      return persist(dataset)
    })
  }
}
