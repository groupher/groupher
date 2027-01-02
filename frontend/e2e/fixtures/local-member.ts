import { execFile } from 'node:child_process'
import { createHash } from 'node:crypto'
import { promisify } from 'node:util'

import { test } from '@playwright/test'

import { resolveCheckout } from '../../../local/dev-hub/src/server/worktree-identity'
import { openLocalEnvironment } from '../../../scenarios/support/environment/local'
import { localInboxTarget } from '../ci/inbox-local-admission.mjs'
import { repoRoot } from './seed'

/** 仅通过既有DevHub只读检查取本run的member标识；不扩展Seed或公开User输出。 */
export async function localMemberId(run: string, login: string) {
  if (
    process.env.CI === 'true' ||
    !/^e2e-[0-9a-f]{8}-[0-9a-f]{3}$/.test(run) ||
    !/^lt-[a-z0-9-]+$/.test(login)
  )
    throw Error('Local member inspection requires the current synthetic fixture')
  const exec = promisify(execFile)
  const checkout = await resolveCheckout(repoRoot)
  const { stdout: head } = await exec('git', ['rev-parse', 'HEAD'], { cwd: repoRoot })
  const environment = await openLocalEnvironment(repoRoot, head.trim())
  const target = localInboxTarget({ ...checkout, head: head.trim() }, environment, repoRoot)
  await environment.assertCurrent()
  const sql = `SELECT json_build_object('id', m.user_id::text, 'database', current_database(), 'readOnly', current_setting('transaction_read_only'))::text
    FROM accounts.oauth_providers m
    JOIN accounts.users u ON u.id=m.user_id
    JOIN accounts.oauth_providers o ON o.provider='local-test-user-v1' AND o.provider_id='${run}/owner'
    JOIN cms.communities c ON c.slug='${run}' AND c.user_id=o.user_id
    WHERE m.provider='local-test-user-v1' AND m.provider_id='${run}/member' AND u.login='${login}'
      AND m.raw->>'tool'='local-test-user-v1' AND m.raw->>'run'='${run}' AND m.raw->>'alias'='member' AND m.raw->>'status'='active'
      AND o.raw->>'tool'='local-test-user-v1' AND o.raw->>'run'='${run}' AND o.raw->>'alias'='owner' AND o.raw->>'status'='active'
      AND o.raw->'communities' @> jsonb_build_array(c.id)`
  const { stdout } = await exec(
    'pnpm',
    ['--silent', 'devhub', 'db', 'inspect', '--target', 'dev', '--sql', sql],
    { cwd: repoRoot, timeout: 15000 },
  )
  const rows = stdout.trim().split('\n').filter(Boolean)
  if (rows.length !== 1)
    throw Error('Run-owned member/owner/community binding did not match exactly once')
  const result = JSON.parse(rows[0])
  if (
    !/^[1-9]\d*$/.test(result.id) ||
    result.database !== target.database ||
    result.readOnly !== 'on'
  )
    throw Error('Member inspection target or read-only identity mismatch')
  await environment.assertCurrent()
  await test.info().attach('scenario.fixture-identity', {
    contentType: 'application/json',
    body: JSON.stringify({
      source: 'existing-devhub-read-only-inspect',
      run,
      role: 'member',
      id: result.id,
      database: target.database,
      worktreeId: target.worktreeId,
      actorLoginHash: createHash('sha256').update(login).digest('hex'),
      ownerCommunityMatched: true,
      readOnly: result.readOnly,
    }),
  })
  return result.id as string
}
