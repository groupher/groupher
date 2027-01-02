import assert from 'node:assert/strict'
import test from 'node:test'
import {
  localInboxTarget,
  localSharedAuthDomain,
} from '../../frontend/e2e/ci/inbox-local-admission.mjs'
const repoRoot = '/expected-secondary'

test('只读Inbox观测严格绑定当前secondary身份和dev库', () => {
  const checkout = {
    root: repoRoot,
    head: 'a'.repeat(40),
    worktreeId: '0123456789abcdef',
    isMainWorktree: false,
  }
  const environment = {
    root: repoRoot,
    head: checkout.head,
    worktreeId: checkout.worktreeId,
    database: 'groupher_isolated_0123456789abcdef_dev',
  }
  assert.equal(localInboxTarget(checkout, environment, repoRoot).database, environment.database)
  for (const [identity, target] of [
    [{ ...checkout, isMainWorktree: true }, environment],
    [{ ...checkout, root: '/other' }, environment],
    [checkout, { ...environment, root: '/other' }],
    [checkout, { ...environment, head: 'b'.repeat(40) }],
    [checkout, { ...environment, worktreeId: 'f'.repeat(16) }],
    [checkout, { ...environment, database: 'groupher_server_dev' }],
    [checkout, { ...environment, database: 'groupher_isolated_0123456789abcdef_test' }],
  ])
    assert.throws(() => localInboxTarget(identity, target, repoRoot))
})

test('共享Cookie只允许匹配当前secondary和实际Auth清理域', () => {
  const checkout = {
    root: repoRoot,
    head: 'a'.repeat(40),
    worktreeId: '0123456789abcdef',
    isMainWorktree: false,
  }
  const environment = {
    ...checkout,
    database: 'groupher_isolated_0123456789abcdef_dev',
    origin: 'https://community.groupher-isolated.localhost',
  }
  const sites = {
    community: environment.origin,
    workspace: 'https://ws.groupher-isolated.localhost',
  }
  const domain = '.groupher-isolated.localhost'
  assert.equal(localSharedAuthDomain(checkout, environment, sites, domain, repoRoot), domain)
  for (const [target, apps, actual] of [
    [environment, sites, '.groupher.localhost'],
    [environment, sites, '.localhost'],
    [environment, { ...sites, workspace: 'https://ws.groupher-other.localhost' }, domain],
    [{ ...environment, origin: 'https://community.groupher.localhost' }, sites, domain],
    [{ ...environment, head: 'b'.repeat(40) }, sites, domain],
  ])
    assert.throws(() => localSharedAuthDomain(checkout, target, apps, actual, repoRoot))
})
