import { execFileSync } from 'node:child_process'
import { realpathSync } from 'node:fs'
import { fileURLToPath } from 'node:url'

const repository = fileURLToPath(new URL('..', import.meta.url))
const environmentExpression = 'GRAPHQL_ENDPOINT|MOCK_GRAPHQL_PATH|PHOENIX_MCP_GRAPHQL|API_SITE'
const environmentMatch = new RegExp(environmentExpression)
const expression = `/(graphiql|((api(/widget)?|mcp|seed)/)?graphql)([^[:alnum:]_-]|$)|${environmentExpression}`
const moduleSpecifiers =
  /(?:^\s*(?:import|export)\s+(?:[^'"]*?\bfrom\s+)?|^\s*}\s*from\s+|(?<!\.\s*)(?<![$\w])(?:import|require)\s*\(\s*)(['"])[^'"]*\1/g

const historical = (path) =>
  /(?:^|\/)(?:migrations|roadmap|issues)\//.test(path) || path.endsWith('CHANGELOG.md')

function ideUse(path, source) {
  if (path === 'docs/architecture/graphql-execution.md') {
    return /^\|\s+`\/graphiql`\s+\|\s+由 Phoenix 渲染 Playground HTML/.test(source)
  }

  if (path === 'backend/api/lib/groupher_server_web/router.ex') {
    return (
      /^\s*\/graphiql\s*$/.test(source) ||
      /^\s*get\("\/graphiql", GroupherServerWeb\.Controller\.GraphQLPlayground, :show\)$/.test(
        source,
      ) ||
      /^\s*match\(:\*, "\/graphiql", GroupherServerWeb\.Controller\.GraphQLPlayground, :method_not_allowed\)$/.test(
        source,
      )
    )
  }

  if (path === 'backend/api/lib/groupher_server_web/controller/page_html/home.html.heex') {
    return /href="https?:\/\/[^"/]+\/graphiql"/.test(source)
  }

  if (path === 'infra/edge-router/src/api.test.ts') {
    return /^\s*\[['"]\/graphiql['"],\s*false\],\s*$/.test(source)
  }

  return (
    path === 'backend/api/test/groupher_server_web/graphql_playground_test.exs' &&
    /\b(?:get|post|put|head|delete|options|patch|conn|http_post|Finch\.build)\(/.test(source)
  )
}

function owner(path) {
  const [area, workspace] = path.split('/')
  return ['backend', 'frontend', 'infra', 'local', 'packages'].includes(area)
    ? `${area}/${workspace}`
    : area
}

/** 将命中记录归类，保留文件位置而省略部署变量值。 */
export function identify(path, line, source) {
  const input = /\.[cm]?[jt]sx?$/.test(path) ? source.replace(moduleSpecifiers, '') : source
  const targets = [
    ...new Set(input.match(/\/(?:graphiql|(?:(?:api(?:\/widget)?|mcp|seed)\/)?graphql)(?![\w-])/g)),
  ]

  if (targets.length === 0) {
    if (!environmentMatch.test(input)) return []
    targets.push('由配置解析')
  }

  const envKeys = [
    ...new Set(
      input.match(
        /\b(?:[A-Z_]*GRAPHQL_ENDPOINTS?|MOCK_GRAPHQL_PATH|PHOENIX_MCP_GRAPHQL|API_SITE)\b/g,
      ),
    ),
  ]

  return targets.map((target) => classify(path, line, input, target, envKeys))
}

function classify(path, line, source, target, envKeys) {
  const docs = path.endsWith('.md')
  const fixture = /(?:^|\/)(?:test|__test__|e2e)\/|\.test\./.test(path)
  const config = /(?:^|\/)(?:\.env|\.dev\.vars)|cloudflare\.config\.|\.ya?ml$/.test(path)

  let purpose = '执行或代理'
  let status = '正常'

  if (target === '/graphiql') {
    if (docs && historical(path)) {
      purpose = '历史记录'
      status = '保留'
    } else if (ideUse(path, source)) {
      purpose = fixture ? 'IDE 合同测试' : 'IDE'
      status = '保留'
    } else {
      purpose = docs ? '现行文档' : fixture ? '测试执行' : '执行或配置'
      status = '迁移'
    }
  } else if (docs) {
    purpose = '文档'
  } else if (target === '/api/graphql') {
    purpose = fixture ? '退役断言' : '退役入口'
    status = fixture ? '保留' : '迁移'
  } else if (path.startsWith('frontend/mock-server/') || envKeys.includes('MOCK_GRAPHQL_PATH')) {
    purpose = 'Mock'
  } else if (target === '/seed/graphql' || path.includes('/seed/')) {
    purpose = 'Seed'
  } else if (['/api/widget/graphql', '/mcp/graphql'].includes(target)) {
    purpose = '专用凭据'
  } else if (fixture) {
    purpose = '测试'
  } else if (config) {
    purpose = '配置'
  } else if (target === '由配置解析' && envKeys.length === 0) {
    purpose = '未分类'
    status = '未分类'
  } else if (target === '由配置解析' && /process\.env|bindings|\bvars\.|runtimeEnv/.test(source)) {
    purpose = '运行时覆盖'
    status = '核对部署值'
  }

  return { path, line, owner: owner(path), purpose, target, status, envKeys }
}

function inventory() {
  let hits
  try {
    hits = execFileSync(
      'git',
      [
        'grep',
        '--untracked',
        '-nI',
        '-E',
        expression,
        '--',
        '.',
        ':!scripts/check-graphql-endpoints*.mjs',
      ],
      { cwd: repository, encoding: 'utf8', maxBuffer: 16 * 1024 * 1024 },
    )
  } catch (error) {
    if (error.status === 1) return []
    throw error
  }

  return hits
    .trimEnd()
    .split('\n')
    .flatMap((hit) => {
      const [, path, line, source] = hit.match(/^(.+?):(\d+):(.*)$/)
      return identify(path, Number(line), source)
    })
}

if (process.argv[1] && realpathSync(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const entries = inventory()
  for (const entry of entries) {
    const { path, line, owner, purpose, target, status, envKeys } = entry
    console.log(
      [`${path}:${line}`, owner, purpose, target, status, envKeys.join(',')].join('\t').trimEnd(),
    )
  }

  const legacy = entries.filter(({ status }) => status === '迁移').length
  const unknown = entries.filter(({ status }) => status === '未分类').length
  console.log(`共 ${entries.length} 处，旧入口待迁移 ${legacy} 处，未分类 ${unknown} 处`)
  if (process.argv.includes('--check') && (legacy || unknown)) process.exitCode = 1
}
