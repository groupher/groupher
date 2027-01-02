import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { mkdtempSync, mkdirSync, writeFileSync, readFileSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'
import test from 'node:test'

test('质量命令失败后继续执行并记录每项身份和耗时', () => {
  const directory = mkdtempSync(join(tmpdir(), 'frontend-quality-'))
  try {
    mkdirSync(join(directory, 'bin'))
    writeFileSync(
      join(directory, 'bin/pnpm'),
      '#!/bin/sh\nprintf "%s\\n" "$4" >> "$TRACE"\nif [ "$4" = lint ]; then exit 7; fi\n',
      { mode: 0o755 },
    )
    writeFileSync(join(directory, 'bin/git'), '#!/bin/sh\necho fixture-revision\n', { mode: 0o755 })
    const result = spawnSync(process.execPath, [resolve('scripts/ci/frontend-quality.mjs')], {
      cwd: directory,
      env: {
        ...process.env,
        PATH: join(directory, 'bin') + ':' + process.env.PATH,
        TRACE: join(directory, 'trace'),
        CI_WORKSPACE: '@groupher/example',
        CI_TARGET: 'example',
        CI_DOMAIN: 'frontend',
        CI_PLAN_ID: 'plan',
        GITHUB_SHA: 'execution',
        CI_HEAD: 'head',
        CI_COMMANDS: '["lint","format:check","type-check"]',
      },
    })
    assert.equal(result.status, 1)
    assert.equal(readFileSync(join(directory, 'trace'), 'utf8'), 'lint\nformat:check\ntype-check\n')
    const receipt = JSON.parse(
      readFileSync(join(directory, '.playwright/ci-receipts/frontend-example.json')),
    )
    assert.equal(receipt.planId, 'plan')
    assert.equal(receipt.actualRevision, 'fixture-revision')
    assert.equal(receipt.head, 'head')
    assert.deepEqual(
      receipt.commands.map((row) => row.status),
      [7, 0, 0],
    )
    assert(receipt.commands.every((row) => row.durationMs >= 0))
  } finally {
    rmSync(directory, { recursive: true, force: true })
  }
})
