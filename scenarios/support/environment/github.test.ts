import { expect, test } from 'bun:test'
import { spawnSync } from 'node:child_process'
import { join } from 'node:path'
import { discoverSystem } from '../../../scripts/scenarios/system.mjs'
import { root } from '../../../scripts/scenarios/validate.mjs'

test('BS2 夹具独立发现，普通业务清单不含自验目标', () => {
  const fixtures = discoverSystem(join(root, 'scripts/scenarios/bs2-ci'))
  expect([...fixtures.keys()]).toEqual(['bs2.github.identity', 'bs2.github.interrupt'])
  for (const unit of fixtures.values()) {
    expect(unit.environment).toBe('github')
    expect(discoverSystem().has(unit.key)).toBe(false)
  }
})

test('缺少 GitHub 运行身份时拒绝执行，且不输出原始环境', () => {
  const env = { ...process.env }
  delete env.GITHUB_ACTIONS
  delete env.GROUPHER_E2E_SEED
  const result = spawnSync(process.execPath, ['scripts/scenarios/bs2-ci.mjs', 'identity'], {
    cwd: root, env, encoding: 'utf8',
  })
  expect(result.status).toBe(1)
  expect(result.stderr.trim()).toBe('BS2 受管自验或回收失败')
})
