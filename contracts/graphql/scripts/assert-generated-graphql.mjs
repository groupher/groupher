import fs from 'node:fs'
import path from 'node:path'
import { fileURLToPath } from 'node:url'

import { observerDocuments, sharedDocuments } from '../../../codegen.ts'

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../../..')
const generated = path.join(root, 'frontend/core/lib/graphql/generated/graphql.ts')
const sharedSource = fs.readFileSync(generated, 'utf8')
const observerSource = fs.readFileSync(
  path.join(path.dirname(generated), 'observer/graphql.ts'),
  'utf8',
)
const documentPaths = new Map([
  ...sharedDocuments.flatMap((pattern) =>
    fs.globSync(pattern, { cwd: root }).map((file) => [file, sharedSource]),
  ),
  ...observerDocuments.map((file) => [file, observerSource]),
])

const requiredMarkers = [
  'export type UserQueryVariables',
  'export type UserQuery',
  'export const UserDocument',
  'export type SessionStateQueryVariables',
  'export type SessionStateQuery',
  'export const SessionStateDocument',
]

const missing = requiredMarkers.filter((marker) => !sharedSource.includes(marker))
if (missing.length) {
  throw new Error(`Generated GraphQL smoke check failed; missing: ${missing.join(', ')}`)
}

const sharedObserverMarkers = new Set()
const allMissing = new Set()
const capitalize = (name) => name.replace(/^./, (character) => character.toUpperCase())

for (const [relativePath, generatedSource] of documentPaths) {
  const markers = []
  const documentSource = fs.readFileSync(path.join(root, relativePath), 'utf8')
  const graphqlDocuments = relativePath.endsWith('.gql')
    ? [documentSource]
    : [...documentSource.matchAll(/\bgraphql\(\s*`([\s\S]*?)`\s*\)/g)].map(
        ([, document]) => document,
      )

  for (const graphqlDocument of graphqlDocuments) {
    for (const [, operation_type, name] of graphqlDocument.matchAll(
      /\b(query|mutation|subscription)\s+([A-Za-z_][A-Za-z0-9_]*)/g,
    )) {
      const suffix = operation_type[0].toUpperCase() + operation_type.slice(1)
      markers.push(`export type ${capitalize(name)}${suffix}`)
      markers.push(`export type ${capitalize(name)}${suffix}Variables`)
      markers.push(`export const ${capitalize(name)}Document`)
    }
    for (const [, name] of graphqlDocument.matchAll(
      /\bfragment\s+([A-Za-z_][A-Za-z0-9_]*)\s+on\b/g,
    )) {
      markers.push(`export type ${name}Fragment`)
      markers.push(`export const ${name}FragmentDoc`)
    }
  }
  for (const marker of markers) {
    if (!generatedSource.includes(marker)) allMissing.add(marker)
    if (generatedSource === observerSource && sharedSource.includes(marker))
      sharedObserverMarkers.add(marker)
  }
}

if (allMissing.size) {
  throw new Error(
    `Generated GraphQL operation coverage failed; missing ${allMissing.size} markers:\n- ${[...allMissing].join('\n- ')}`,
  )
}

if (sharedObserverMarkers.size) {
  throw new Error(
    `Observer operations leaked into the shared registry:\n- ${[...sharedObserverMarkers].join('\n- ')}`,
  )
}

console.log(`Generated GraphQL smoke check passed (${documentPaths.size} source files)`)
