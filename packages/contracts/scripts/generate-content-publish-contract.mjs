import { readFile, writeFile } from 'node:fs/promises'
import { fileURLToPath } from 'node:url'

import { contractPaths } from './registry.mjs'

const paths = contractPaths('content-publish')
const source = JSON.parse(await readFile(paths.inputs[0], 'utf8'))
const tsTarget = paths.outputs[0]
const exTarget = paths.outputs[1]

const entries = Object.entries(source.errorCodes)
const tsCodes = entries.map(([name, code]) => `  ${name}: ${code},`).join('\n')
const ts = `// Generated from content-publish.json by scripts/generate-content-publish-contract.mjs. Do not edit directly.\nexport const CONTENT_BODY_SCHEMA_VERSION = ${source.bodySchemaVersion} as const\n\nexport const CONTENT_PUBLISH_ERROR_CODE = {\n${tsCodes}\n} as const\n\nexport type TContentPublishErrorCode =\n  (typeof CONTENT_PUBLISH_ERROR_CODE)[keyof typeof CONTENT_PUBLISH_ERROR_CODE]\n`

const errorLines = entries
  .map(([name, code]) => {
    const reason = name.toLowerCase()
    const actions = name === 'COMMAND_ID_CONFLICT' ? '' : ', actions: [:reconcile]'
    return `      error(:${reason}, code: ${code}${actions})`
  })
  .join('\n')
const ex = `# Generated from content-publish.json by packages/contracts/scripts/generate-content-publish-contract.mjs. Do not edit directly.\ndefmodule GroupherServer.CMS.ContentPublishContract do\n  @moduledoc \"\"\"\n  Registers generated Content Publisher error codes at the CMS ErrorCat boundary.\n\n      content-publish.json -> generated registration macro -> CMS.ErrorCat\n  \"\"\"\n\n  @body_schema_version ${source.bodySchemaVersion}\n\n  @doc \"Returns the canonical persisted Article and Comment body schema version.\"\n  def body_schema_version, do: @body_schema_version\n\n  @doc \"Injects the generated Publisher conflict errors into the calling ErrorCat module.\"\n  defmacro define_errors do\n    quote do\n${errorLines}\n    end\n  end\nend\n`

const outputs = [
  [tsTarget, ts],
  [exTarget, ex],
]

if (process.argv.includes('--check')) {
  const mismatches = []
  for (const [target, expected] of outputs) {
    const actual = await readFile(target, 'utf8')
    if (actual !== expected) mismatches.push(fileURLToPath(target))
  }
  if (mismatches.length) {
    console.error(`Generated content publish contract is stale:\n${mismatches.join('\n')}`)
    process.exitCode = 10
  }
} else {
  await Promise.all(outputs.map(([target, content]) => writeFile(target, content)))
}
