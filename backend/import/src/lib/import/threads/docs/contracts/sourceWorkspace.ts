/**
 * Implements the Src Lib Import Threads Docs Contracts SourceWorkspace boundary inside Import.
 *
 * Business position:
 *
 *   Workspace proxy / Phoenix import job
 *     -> Import module
 *     -> canonical source tree / apply batch
 *     -> Phoenix persistence boundary
 */

export type TSourceFile = {
  path: string
  sizeBytes: number
}

export type TSourceWorkspace = {
  files: readonly TSourceFile[]
  readImage?: (path: string) => Promise<Uint8Array | null>
  readText: (path: string) => Promise<string>
  revision: string
}
