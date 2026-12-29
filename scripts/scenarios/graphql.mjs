import { mkdirSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'

import { print } from 'graphql'

import * as generated from '../../frontend/core/lib/graphql/generated/graphql.ts'

const output = process.argv[2]
if (!output) throw new Error('需要 GraphQL 文档输出目录')
mkdirSync(output, { recursive: true })

// TypedDocumentNode 已包含操作及构建时展开的全部 Fragment。
for (const [key, document] of Object.entries(generated)) {
  if (!key.endsWith('Document') || document?.kind !== 'Document') continue
  const operation = document.definitions.find(({ kind }) => kind === 'OperationDefinition')
  if (operation?.name)
    writeFileSync(join(output, operation.name.value + '.graphql'), print(document))
}
