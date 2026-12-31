import path from 'node:path'
import { fileURLToPath, pathToFileURL } from 'node:url'

export const repoRoot = fileURLToPath(new URL('../../../', import.meta.url))
const generated = (
  name,
  owner,
  outputs,
  extraInputs = [],
  source = `packages/contracts/${name}.json`,
) => ({
  name,
  owner,
  kind: 'generated',
  inputs: [source, ...extraInputs],
  outputs,
  generator: `packages/contracts/scripts/generate-${name}-contract.mjs`,
  checks: [
    {
      name: 'freshness',
      environment: 'bun',
    },
  ],
})
export const monitorSnapshot = 'backend/api/priv/monitor_operations.generated.json'
export const publicSnapshots = [
  'packages/contracts/operations/public.graphql',
  'packages/contracts/operations/operations.generated.json',
]
export const registry = [
  generated('auth', 'Auth', [
    'packages/contracts/src/auth.generated.ts',
    'backend/api/lib/groupher_server/auth/contract.ex',
  ]),
  generated('content-publish', 'CMS', [
    'packages/contracts/src/content-publish.generated.ts',
    'backend/api/lib/groupher_server/cms/content_publish_contract.ex',
  ]),
  generated(
    'gate',
    'Passport',
    [
      'packages/contracts/src/gate.generated.ts',
      'backend/api/lib/groupher_server/passport/gate_action.ex',
    ],
    [
      'backend/api/config/config.exs',
      'packages/contracts/scripts/validate-gate-contract.mjs',
      'frontend/core/config/oxfmt.json',
    ],
    'packages/contracts/permissions/actions.contract.json',
  ),
  generated('review-ai', 'Review AI', ['packages/contracts/src/review-ai.generated.ts']),
  generated('view-counting', 'CMS', ['packages/contracts/src/view-counting.generated.ts']),
  generated(
    'community-article-trash',
    'CMS',
    [
      'packages/contracts/src/community-article-trash.generated.ts',
      'backend/api/lib/groupher_server/cms/community_article_trash_contract.ex',
    ],
    ['backend/api/config/config.exs'],
  ),
  generated('gate-error', 'CMS', [
    'packages/contracts/src/gate-error.generated.ts',
    'backend/api/lib/groupher_server/cms/gate/error_contract.ex',
  ]),
  generated('notice', 'Messaging', [
    'packages/contracts/src/notice.generated.ts',
    'backend/api/lib/groupher_server/messaging/notice_contract.generated.ex',
  ]),
  {
    name: 'public-operations',
    owner: 'GraphQL',
    kind: 'derived',
    inputs: [
      'backend/api/lib/mix/tasks/graphql.export_public_contract.ex',
      'backend/api/lib/mix/tasks/graphql.export_ticket_operation.ex',
      'backend/api/priv/create_ticket_from_post.graphql',
      'frontend/core/config/oxfmt.json',
      'packages/contracts/scripts/report-public-contract.mjs',
      'docs/migrations/evidence/public-contract-v2.1-reviewed.json',
    ],
    outputs: [
      ...publicSnapshots,
      monitorSnapshot,
      'frontend/core/schemas/pages/ticket-operation.generated.ts',
    ],
    generator: 'packages/contracts/scripts/export-operations.mjs',
    checks: [
      { name: 'freshness', environment: 'mix' },
      {
        name: 'review',
        environment: 'bun',
        command: ['bun', 'packages/contracts/scripts/report-public-contract.mjs', '--check'],
      },
    ],
  },
  {
    name: 'mcp-tools',
    owner: 'MCP',
    kind: 'derived',
    inputs: [
      'backend/mcp/src/manifest.ts',
      'backend/mcp/src/registry.ts',
      'backend/mcp/src/public-contract.ts',
      'backend/mcp/src/client.ts',
      'backend/mcp/test/catalog-entry.ts',
      ...publicSnapshots,
      'backend/mcp/src/feedback.ts',
      'frontend/core/config/oxfmt.json',
    ],
    outputs: ['packages/contracts/mcp/tools.contract.json'],
    generator: 'backend/mcp/test/generate-tools-contract.ts',
    checks: [
      {
        name: 'freshness',
        environment: 'bun',
      },
    ],
  },
  {
    name: 'public-cache',
    owner: 'Public Cache',
    kind: 'validated',
    inputs: [
      'packages/contracts/public-cache.json',
      'packages/contracts/fixtures/public-cache-tags-v1.json',
    ],
    outputs: [],
    checks: [
      {
        name: 'template',
        environment: 'node',
        command: ['node', 'packages/contracts/scripts/check-public-cache-template.mjs'],
      },
      {
        name: 'typescript',
        environment: 'bun',
        cwd: 'packages/contracts',
        command: [
          'bun',
          'x',
          '--bun',
          '--no-install',
          'vitest',
          '--config',
          'vitest.config.mts',
          'run',
          'src/public-cache.test.ts',
        ],
      },
      {
        name: 'elixir',
        environment: 'elixir',
        failureSignals: 'contracts-v1',
        command: ['node', 'packages/contracts/scripts/check-public-cache-elixir.mjs'],
      },
    ],
  },
]
/** 为领域生成器提供登记的权威输入和全部产物的绝对 URL。 */
export function contractPaths(name) {
  const entry = registry.find((entry) => entry.name === name)
  if (!entry) throw new Error(`Unknown contract: ${name}`)
  return {
    inputs: entry.inputs.map((file) => pathToFileURL(path.join(repoRoot, file))),
    outputs: entry.outputs.map((file) => pathToFileURL(path.join(repoRoot, file))),
  }
}
