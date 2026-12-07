/**
 * Runtime composition for PreviewStore.
 *
 *   local / CI -> filesystem adapter -> FilesPreviewStore
 *   production -> explicit R2 composition in the Worker entrypoint
 *
 * @see docs/import/import-file-sdk.md
 */
import path from 'node:path'

import { Files } from 'files-sdk'
import { fs } from 'files-sdk/fs'

import FilesPreviewStore from './filesPreviewStore'
import type { PreviewStore } from './previewStore'

type TPreviewStoreEnvironment = Record<string, string | undefined>

/** Selects and configures the Files SDK backend for the current runtime. */
export const createImportFiles = (
  environment: TPreviewStoreEnvironment = process.env,
  workingDirectory = process.cwd(),
): Files => {
  const configured = environment.DOCS_IMPORT_PREVIEW_STORE?.trim().toLowerCase()
  if (configured && configured !== 'local') {
    throw new Error('DOCS_IMPORT_PREVIEW_STORE only supports "local" in the Node adapter.')
  }
  const inCI = environment.CI === 'true' || environment.CI === '1'
  if (environment.NODE_ENV === 'production' && !inCI && configured !== 'local') {
    throw new Error('DOCS_IMPORT_PREVIEW_STORE is required for the Node adapter; Workers use R2.')
  }
  const adapter = fs({
    root:
      environment.DOCS_IMPORT_PREVIEW_DIR?.trim() || path.join(workingDirectory, '.tmp', 'import'),
  })

  return new Files({ adapter, prefix: 'import/previews' })
}

/** Builds an uncached PreviewStore, primarily for composition and tests. */
export const createPreviewStore = (
  environment: TPreviewStoreEnvironment = process.env,
  workingDirectory = process.cwd(),
): PreviewStore => new FilesPreviewStore(createImportFiles(environment, workingDirectory))
