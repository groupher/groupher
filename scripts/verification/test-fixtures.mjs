import { mkdtempSync, realpathSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'

/** 创建独立临时目录，在当前测试结束时清理。 */
export function tempDir(t, prefix) {
  const dir = mkdtempSync(join(realpathSync(tmpdir()), prefix))
  t.after(() => rmSync(dir, { recursive: true, force: true }))
  return dir
}

/** 在 Bun 文件加载时注册一次清理钩子，每轮只清理本文件创建的目录。 */
export function bunTempDir(afterEach) {
  const cleanups = []
  afterEach(() => {
    for (const cleanup of cleanups.splice(0)) cleanup()
  })
  return (prefix) => tempDir({ after: (cleanup) => cleanups.push(cleanup) }, prefix)
}

/** 构造默认无需采样的必测项，允许用例覆盖目标和采样要求。 */
export const item = (key = 'case-1', options = {}) => ({
  key,
  targets: [],
  sampleRequired: false,
  ...options,
})
/** 构造单分片 ExUnit 执行计划，每次创建独立的原生身份和测试项。 */
export const producer = (options = {}) => ({
  producerId: 'unit',
  runner: 'exunit',
  side: 'candidate',
  shard: 1,
  required: true,
  cleanupRequired: false,
  maxRetries: 0,
  native: { workflow: 'local', run: 'local', job: 'unit', attempt: 1 },
  items: [item()],
  ...options,
})
/** 构造首次执行通过的记录，失败和重试由用例显式指定。 */
export const record = (options = {}) => ({
  key: 'case-1',
  status: 'passed',
  retry: 0,
  durationMs: 1,
  steps: [],
  sampleValid: true,
  ...options,
})

/** 构造需要清理环境的 SQL 执行计划，留空待测项。 */
export const sqlProducer = () =>
  producer({
    producerId: 'sql',
    runner: 'sql',
    native: { workflow: 'local', run: 'local', job: 'sql', attempt: 1 },
    cleanupRequired: true,
    items: [],
  })

/** 创建本地工作树计划的基础输入，各场景独立填充策略与执行者。 */
export const planInput = () => ({
  version: 1,
  workspaceId: 'work',
  mode: 'workspace',
  source: 'local',
  scope: 'affected',
  baseCommit: 'a'.repeat(40),
  candidateCommit: 'b'.repeat(40),
  workspaceDigest: 'c'.repeat(64),
  policy: {},
  environment: {},
  tools: {},
  sampling: {},
  resources: [],
})
