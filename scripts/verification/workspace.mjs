import { execFileSync } from 'node:child_process'
import { lstatSync, readFileSync, realpathSync } from 'node:fs'
import { join } from 'node:path'

import { digest } from '../scenarios/select.mjs'

/** 与 Scenario 的 workingRevision 使用相同的路径排序、删除标记和内容摘要。 */
export function inspectWorkspace(cwd, base = 'HEAD') {
  const git = (...args) =>
    execFileSync('git', args, { cwd, encoding: 'utf8', maxBuffer: 16 * 1024 * 1024 })
  const root = realpathSync(git('rev-parse', '--show-toplevel').trimEnd())
  cwd = root
  const rev = (ref) => git('rev-parse', '--verify', '--end-of-options', ref + '^{commit}').trim()
  const paths = (...args) =>
    git(...args)
      .split('\0')
      .filter(Boolean)
  const candidateCommit = rev('HEAD')
  // 默认基线与候选取自同一次 HEAD 解析，末尾仍独立复核 HEAD。
  const baseCommit = base === 'HEAD' ? candidateCommit : rev(base)
  const diff = (...refs) => paths('diff', '--no-renames', '--name-only', '-z', ...refs, '--')
  const unstaged = new Set([
    ...diff(candidateCommit),
    ...paths('ls-files', '-z', '--others', '--exclude-standard'),
  ])
  const changed = new Set(baseCommit === candidateCommit ? [] : diff(baseCommit, candidateCommit))
  const entries = [...new Set([...unstaged, ...changed])]
    .sort((a, b) => a.localeCompare(b, 'en'))
    .map((file) => {
      let hash = null
      const path = join(root, file)
      const stat = lstatSync(path, { throwIfNoEntry: false })
      if (stat) {
        if (!stat.isFile() || realpathSync(path) !== path) throw new Error('工作区变更并非常规文件')
        hash = digest(readFileSync(path))
      }
      return [file, hash]
    })
  if (rev('HEAD') !== candidateCommit) throw new Error('读取期间候选提交变化')
  return {
    workspaceId: digest(root).slice(0, 16),
    baseCommit,
    candidateCommit,
    workspaceDigest: digest(entries.filter(([file]) => unstaged.has(file))),
    changes: entries.map(([file, hash]) => ({
      pathDigest: digest(file),
      hash,
      committed: changed.has(file),
      working: unstaged.has(file),
    })),
  }
}

const same = (plan, version) =>
  version?.workspaceId === plan.workspaceId &&
  version.candidateCommit === plan.candidateCommit &&
  version.workspaceDigest === plan.workspaceDigest

/** 固定版本服务必须另行证明其加载的提交和工作区，其他执行器独立判定。 */
export function fixedAdmission(plan, version) {
  if (!same(plan, version)) return 'version-mismatch'
  if (version.workspaceDigest !== digest([])) return 'dirty-checkout'
  return null
}

/**
 * 按采集顺序归属已经完成的阶段。可变输入一旦漂移便不再恢复；
 * 不可变输入仍可证明其自身版本，当前工作区时效单独计算。
 */
export function provenance(plan, observations, current) {
  const producers = new Set(plan.producers.map((p) => p.producerId))
  const covered = new Set()
  const untrusted = new Set()
  let drift = false
  let gap = false
  for (const { producerId, coverage, version, changed } of observations) {
    if (coverage === 'checkpoint' && producerId === undefined) {
      if (!same(plan, version)) drift = true
      continue
    }
    if (!producers.has(producerId)) throw new Error('未知阶段')
    const matches = same(plan, version)
    if (coverage === 'immutable') {
      if (!matches) untrusted.add(producerId)
    } else {
      if (changed === true || (version && !matches)) drift = true
      if (coverage !== 'monitored' || !version) gap = true
      if (gap || drift) untrusted.add(producerId)
    }
    covered.add(producerId)
  }
  const freshness =
    drift || (current && !same(plan, current)) ? 'stale' : gap || !current ? 'unknown' : 'current'
  return { freshness, untrusted: [...untrusted], covered: [...covered], drift, gap }
}
