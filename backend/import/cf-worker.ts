/**
 * Cloudflare Worker entrypoint for Import.
 *
 * HTTP request -> import routes -> Phoenix and Cloudflare bindings
 */
import type { R2Bucket, Workflow } from '@cloudflare/workers-types'
import { WorkflowEntrypoint, type WorkflowEvent, type WorkflowStep } from 'cloudflare:workers'

import { createApp } from './src/app'
import { packageFile, uploadArchive } from './src/lib/import/archive'
import { createR2PreviewStore } from './src/lib/import/core/preview-store/cloudflare'
import type { Dispatch } from './src/lib/import/core/workflowInstance'
import { differenceBody } from './src/lib/import/difference'
import { dispatchImport } from './src/lib/import/http'
import { savePreview } from './src/lib/import/preview'
import { handleDocExport } from './src/lib/import/threads/docs/export'
import { runImportApply } from './workers/importApply'
import { ImportWorkflow } from './workers/importWorkflow'

type Env = {
  ARTIFACTS: R2Bucket
  ANALYSIS_WORKFLOW: Workflow<Dispatch>
  APPLY_WORKFLOW: Workflow<Dispatch>
  IMPORT_COMPLETION_SECRET: string
  ENVIRONMENT: string
  PHOENIX_GRAPHQL_ENDPOINT: string
  SERVICE_AUTH_ISSUER: string
  SERVICE_AUTH_JWKS_URL: string
  DOCUMENT_CONVERTER_APP_ENDPOINT: string
}

const disableUnsupportedConsoleTask = (): void => {
  try {
    Object.defineProperty(console, 'createTask', { configurable: true, value: undefined })
  } catch {
    // React's development runtime only uses this optional inspector hook.
  }
}

/** Unit execution claims once and resumes only unfinished staging items. */
export class ApplyWorkflow extends WorkflowEntrypoint<Env, Dispatch> {
  async run(event: WorkflowEvent<Dispatch>, step: WorkflowStep): Promise<void> {
    await runImportApply(event, step, this.env.ARTIFACTS)
  }
}

export default {
  async fetch(request: Request, env: Env): Promise<Response> {
    disableUnsupportedConsoleTask()
    const [documentImporter, workerPlatform] = await Promise.all([
      import('./src/lib/document-importer/http'),
      import('./src/lib/document-importer/workerPlatform'),
    ])
    const app = createApp({
      environment: {
        ...process.env,
        ENVIRONMENT: env.ENVIRONMENT,
      },
      handlers: {
        importDocument: (request) =>
          documentImporter.handleDocumentImportRequest(request, {
            converterEndpoint: env.DOCUMENT_CONVERTER_APP_ENDPOINT,
            importDocumentationUrl: workerPlatform.importDocumentationUrlOnWorker,
          }),
        uploadArchive: (request, token, trace) =>
          uploadArchive(request, token, env.ARTIFACTS, env.IMPORT_COMPLETION_SECRET, trace),
        differenceBody: (request) => differenceBody(request, env.ARTIFACTS),
        packageFile: (request) => packageFile(request, env.ARTIFACTS),
        savePreview: (request) => savePreview(request, createR2PreviewStore(env.ARTIFACTS)),
        exportDocs: handleDocExport,
        dispatch: (request, operation) => dispatchImport(request, env, operation),
      },
    })
    return app.fetch(request)
  },
}

export { ImportWorkflow }
