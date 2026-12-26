import { expect, test } from 'bun:test'

import { databaseTargetForEnvironment } from '../../../local/dev-hub/src/server/database-ownership.ts'
import { verifyLocalEnvironment } from './local.ts'

const checkout = {
  root: '/fixture/checkout',
  head: 'a'.repeat(40),
  worktreeId: '1234567890abcdef',
  role: 'secondary' as const,
}

function snapshot() {
  const slug = 'isolated'
  const target = databaseTargetForEnvironment({ ...checkout, slug }, 'dev')
  const run = {
    instanceId: 'instance-a',
    mode: 'full',
    phase: 'running',
    port: 4311,
    servicePorts: { phoenix: 4101, auth: 4102, community: 4103 },
  }
  return {
    identity: {
      repoRoot: checkout.root,
      instanceId: run.instanceId,
      apiOrigin: 'http://127.0.0.1:4311',
      apiVersion: 1,
      role: checkout.role,
      mode: run.mode,
    },
    doctor: {
      checkout: { ...checkout },
      registration: { slug, role: checkout.role, run },
      databases: { dev: { target, pending: [] as string[], unknown: [] as string[] } },
      services: Object.entries(run.servicePorts).map(([id, port], index) => ({
        id,
        status: 'running',
        pid: index + 1,
        localUrl: `http://127.0.0.1:${port}/health`,
        publicUrl:
          id === 'community' ? 'https://community.groupher-isolated.localhost/home/post' : null,
      })),
      serviceDependencies: { conclusion: { status: 'running' } },
      issues: [] as { component: string }[],
    },
  }
}

test('受管入口只使用核验过的 checkout、实例和开发库', () => {
  const input = snapshot()
  const result = verifyLocalEnvironment(checkout, input)
  expect(result.origin).toBe('https://community.groupher-isolated.localhost')
  expect(result.database).toBe(input.doctor.databases.dev.target.database)
  expect(result.instanceId).toBe(input.identity.instanceId)
  expect(result.services).toHaveLength(3)
})

test('拒绝错工作树、版本、注册实例、控制面和协议版本', () => {
  for (const change of [
    (input: ReturnType<typeof snapshot>) => {
      input.identity.repoRoot = '/fixture/other'
    },
    (input: ReturnType<typeof snapshot>) => {
      input.doctor.checkout.head = 'b'.repeat(40)
    },
    (input: ReturnType<typeof snapshot>) => {
      input.identity.instanceId = 'instance-b'
    },
    (input: ReturnType<typeof snapshot>) => {
      input.doctor.registration.run.phase = 'starting'
    },
    (input: ReturnType<typeof snapshot>) => {
      input.identity.mode = 'control-only'
    },
    (input: ReturnType<typeof snapshot>) => {
      input.identity.apiVersion = 2
    },
    (input: ReturnType<typeof snapshot>) => {
      input.identity.apiOrigin = 'http://127.0.0.1:4312'
    },
  ]) {
    const input = snapshot()
    change(input)
    expect(() => verifyLocalEnvironment(checkout, input)).toThrow('System 环境身份不符')
  }
})

test('拒绝错库、待迁移、未知版本、异常服务及错误入口', () => {
  for (const change of [
    (input: ReturnType<typeof snapshot>) => {
      input.doctor.databases.dev.target.purpose = 'test'
    },
    (input: ReturnType<typeof snapshot>) => {
      input.doctor.databases.dev.target.database = 'groupher_server_dev'
    },
    (input: ReturnType<typeof snapshot>) => {
      input.doctor.databases.dev.pending.push('pending')
    },
    (input: ReturnType<typeof snapshot>) => {
      input.doctor.databases.dev.unknown.push('unknown')
    },
    (input: ReturnType<typeof snapshot>) => {
      input.doctor.issues.push({ component: 'database:dev' })
    },
    (input: ReturnType<typeof snapshot>) => {
      input.doctor.services[0].status = 'stopped'
    },
    (input: ReturnType<typeof snapshot>) => {
      input.doctor.services[1].localUrl = 'http://127.0.0.1:9999'
    },
    (input: ReturnType<typeof snapshot>) => {
      input.doctor.services[2].publicUrl = 'https://community.groupher.localhost'
    },
    (input: ReturnType<typeof snapshot>) => {
      input.doctor.services[2].publicUrl = 'http://community.groupher-isolated.localhost'
    },
  ]) {
    const input = snapshot()
    change(input)
    expect(() => verifyLocalEnvironment(checkout, input)).toThrow()
  }
})
