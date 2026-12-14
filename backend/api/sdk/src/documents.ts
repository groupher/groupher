import { readFile } from 'node:fs/promises'

import { ApiSdkError } from './errors.ts'

const documents = new Map<string, Promise<string>>()
const documentName = /^[a-z0-9]+(?:_[a-z0-9]+)*(?:\/[a-z0-9]+(?:_[a-z0-9]+)*)*$/

/**
 * Reads one formal operation from the package's own gql directory. The packaged `files`
 * list ships `gql/` next to `dist/`, so an installed SDK never reads the host checkout.
 */
export function loadDocument(document: string): Promise<string> {
  if (!documentName.test(document))
    throw new ApiSdkError(`Invalid GraphQL document name: ${document}.`, {
      code: 'invalid_document',
      document,
    })

  const cached = documents.get(document)
  if (cached) return cached

  const file = new URL(`../gql/${document}.gql`, import.meta.url)
  const content = readFile(file, 'utf8')
  documents.set(document, content)
  return content
}
