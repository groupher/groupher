import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { mkdirSync, mkdtempSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'

/** 用真实浅仓库核对阈值、完整兜底和分叉，不依赖远端或共享工作树。 */
export function withPrHistoryFixtures(check, { divergedShallow = false } = {}) {
  const root = mkdtempSync(join(tmpdir(), 'ci-pr-history-'))
  const origin = join(root, 'origin')
  const git = (cwd, args, input) => {
    const result = spawnSync('git', args, { cwd, input, encoding: 'utf8' })
    assert.equal(result.status, 0, result.stderr)
    return result.stdout.trim()
  }
  try {
    mkdirSync(origin)
    git(origin, ['init', '--quiet', '--initial-branch=main'])
    let stream = ''
    for (let index = 1; index <= 400; index++) {
      stream += `commit refs/heads/main\nmark :${index}\ncommitter Test <test@example.com> ${index} +0000\ndata 6\nchange\n`
      if (index > 1) stream += `from :${index - 1}\n`
      stream += `M 100644 inline file\ndata ${String(index).length}\n${index}\n\n`
    }
    stream += 'commit refs/heads/diverged\ncommitter Test <test@example.com> 401 +0000\ndata 6\nbranch\nfrom :270\nM 100644 inline other\ndata 1\nx\n\n'
    git(origin, ['fast-import', '--quiet'], stream)
    const head = git(origin, ['rev-parse', 'main'])
    for (const [name, baseRef, remainsShallow] of [
      ['near', 'main~129', true],
      ['deep', 'main~300', false],
      ['diverged', 'diverged', false],
    ]) {
      const checkout = join(root, name)
      git(root, ['clone', '--quiet', '--depth=128', '--branch=main', `file://${origin}`, checkout])
      const base = git(origin, ['rev-parse', baseRef])
      const after = check({ checkout, base, head, remainsShallow, git })
      assert.equal(
        git(checkout, ['rev-parse', '--is-shallow-repository']),
        String(name === 'diverged' ? divergedShallow : remainsShallow),
        name,
      )
      assert.equal(
        git(checkout, ['diff', `${base}...${head}`]),
        git(origin, ['diff', `${base}...${head}`]),
      )
      assert.equal(git(checkout, ['rev-parse', 'HEAD']), head)
      after?.()
    }
  } finally {
    rmSync(root, { recursive: true, force: true })
  }
}
