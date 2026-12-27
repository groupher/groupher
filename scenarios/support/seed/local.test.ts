import { expect, test } from 'bun:test'
import { mkdir, mkdtemp, rm, writeFile } from 'node:fs/promises'
import { join } from 'node:path'

import { createLocalSeed } from './local.ts'

const run = 'system-fixture'
const environment = {
  root: '/fixture/checkout',
  instanceId: 'instance-a',
  assertCurrent: async () => {},
}
const account = (alias: string) => ({ alias, login: `user-${alias}`, status: 'active' })
const profiles = ['owner', 'editor', 'limited'].map(account)

test('从指定 checkout 直接调用 Bun Seed CLI', async () => {
  const scratch = join(process.cwd(), '.playwright')
  await mkdir(scratch, { recursive: true })
  const root = await mkdtemp(join(scratch, 'seed-cli-'))
  try {
    const cli = join(root, 'local/dev-hub/src/server')
    await mkdir(cli, { recursive: true })
    await writeFile(
      join(cli, 'cli.ts'),
      `
        import { fileURLToPath } from 'node:url'
        const expected = ['seed', 'case', 'theme-edit-permission', '--community',
          ${JSON.stringify(run)}, '--run', ${JSON.stringify(run)}, '--json']
        if (JSON.stringify(process.argv.slice(2)) !== JSON.stringify(expected) ||
            process.env.GROUPHER_USER_TOKEN) process.exit(1)
        console.log(JSON.stringify({
          ...${JSON.stringify(response(['case', 'theme-edit-permission']))},
          environment: fileURLToPath(new URL('../../../../', import.meta.url)),
        }))
      `,
    )
    const seed = createLocalSeed({ ...environment, root }, run)
    await expect(seed.prepareCommunity()).resolves.toEqual({ community: run, owner: 'owner' })
  } finally {
    await rm(root, { recursive: true })
  }
})

test('旧 36 字符 run 超出社区 slug 上限，拒绝在发起 Seed 前创建社区', async () => {
  let calls = 0
  const seed = createLocalSeed(environment, 'sys-' + 'a'.repeat(32), async () => {
    calls++
    return '{}'
  })
  await expect(seed.prepareCommunity()).rejects.toThrow('slug 超长')
  expect(calls).toBe(0)
})

function envelope(command: string, result: unknown, status = 'completed') {
  return { environment: environment.root, run, command, status, result }
}

function response(args: string[]) {
  const command = args.slice(0, 2).join(' ')
  const alias = args[3]
  switch (command) {
    case 'case theme-edit-permission':
      return envelope(command, {
        owner: profiles[0],
        editor: profiles[1],
        limited: profiles[2],
        community: { slug: run },
      })
    case 'user create':
      return envelope(command, [account(alias)])
    case 'user list':
      return envelope(command, profiles)
    case 'user login':
      return envelope(command, {
        login: account(alias).login,
        accessToken: `private-${alias}`,
        accessExpiresAt: '2099-01-01T00:00:00Z',
      })
    case 'article create':
      return envelope(command, {
        ownerLogin: 'user-owner',
        community: run,
        thread: 'post',
        key: 'first',
        publish: true,
        articleId: 'article',
        snapshotId: 'snapshot',
      })
    case 'cleanup run': {
      const status = args.includes('--apply') ? 'cleaned' : 'report'
      return envelope(
        command,
        {
          status,
          blockers: [],
          accounts_retained: profiles,
          communities_retained: [{ slug: run }],
          communities_to_archive: [],
          article_fixtures_retained: [],
          errors: [],
        },
        status,
      )
    }
    default:
      throw new Error('Unexpected fixture command')
  }
}

test('固定 run 和社区，只有当前 owner 的发布命令携带凭据', async () => {
  const calls: { args: string[]; token?: string }[] = []
  const seed = createLocalSeed(environment, run, async (root, args, token) => {
    expect(root).toBe(environment.root)
    expect(args.slice(-3)).toEqual(['--run', run, '--json'])
    calls.push({ args, token })
    return JSON.stringify(response(args))
  })
  await seed.prepareCommunity()
  await seed.createUser('member')
  const owner = await seed.login('owner')
  const member = await seed.login('member')
  expect(JSON.stringify(owner)).not.toContain('private-owner')
  await expect(seed.publishPost(member, 'first', 'Title', 'Body')).rejects.toThrow('发布身份')
  await expect(seed.publishPost({ ...owner }, 'first', 'Title', 'Body')).rejects.toThrow('发布身份')
  expect(await seed.publishPost(owner, 'first', 'Title', 'Body')).toEqual({
    articleId: 'article',
    snapshotId: 'snapshot',
  })
  expect(calls.map(({ token }) => token)).toEqual([
    undefined,
    undefined,
    undefined,
    undefined,
    'private-owner',
  ])
  expect(JSON.stringify(calls.map(({ args }) => args))).not.toContain('private-owner')
  seed.close()
  expect(() => owner.accessToken()).toThrow('已关闭')
})

test('错 checkout、run、命令、状态、结果和私密异常均失败且不泄露原文', async () => {
  for (const change of [
    { environment: '/other/checkout' },
    { environment: 'fixture/checkout' },
    { run: 'other' },
    { command: 'user login' },
    { status: 'partial' },
    { result: null },
    { result: [account('other')] },
  ]) {
    const seed = createLocalSeed(environment, run, async () =>
      JSON.stringify({
        ...envelope('user create', [account('owner')]),
        ...change,
        private: 'secret',
      }),
    )
    await expect(seed.createUser('owner')).rejects.toThrow(
      'Seed: ' + (Array.isArray(change.result) ? 'account-mismatch' : 'envelope-mismatch'),
    )
  }
  for (const [diagnostic, execute] of [
    ['invalid-json', async () => 'invalid secret'],
    [
      'command-exit',
      async () => {
        throw new Error('secret')
      },
    ],
    [
      'create-community',
      async () => {
        throw Object.assign(new Error('secret'), {
          stderr: JSON.stringify({
            phase: 'create-community',
            message: 'secret',
            details: 'secret',
          }),
        })
      },
    ],
    [
      'command-exit',
      async () => {
        throw Object.assign(new Error('secret'), { stderr: '{"phase":"secret"}' })
      },
    ],
  ] as const) {
    const seed = createLocalSeed(environment, run, execute)
    const message = await seed.createUser('owner').then(
      () => 'unexpected success',
      (error: Error) => error.message,
    )
    expect(message).toBe(`Seed: ${diagnostic}`)
  }
})

test('环境变化在 Seed 子进程前阻断，未登记用户与错误登录不能获得会话', async () => {
  let calls = 0
  const seed = createLocalSeed(
    {
      ...environment,
      assertCurrent: async () => {
        throw new Error('环境已变化')
      },
    },
    run,
    async () => {
      calls++
      return '{}'
    },
  )
  await expect(seed.prepareCommunity()).rejects.toThrow('Seed: target-check')
  expect(calls).toBe(0)
  expect(() => createLocalSeed(environment, 'home')).toThrow('run')
  const wrong = createLocalSeed(environment, run, async (_, args) => {
    if (args[1] === 'login') return JSON.stringify(response(['user', 'login', '--as', 'other']))
    return JSON.stringify(response(args))
  })
  await expect(wrong.login('owner')).rejects.toThrow('不属于本轮')
  await wrong.createUser('owner')
  await expect(wrong.login('owner')).rejects.toThrow('登录身份')
})

test('清理预览阻塞或归属不符时拒绝 apply，成功后关闭会话', async () => {
  for (const change of [
    { blockers: ['busy'] },
    { accounts_retained: [account('foreign')] },
    { communities_retained: [{ slug: 'foreign' }] },
    { article_fixtures_retained: [{ status: 'pending' }] },
    {},
  ]) {
    let applied = false
    const seed = createLocalSeed(environment, run, async (_, args) => {
      const value = response(args)
      if (args.includes('--apply')) applied = true
      if (args[0] === 'cleanup' && !applied) Object.assign(value.result as object, change)
      return JSON.stringify(value)
    })
    await seed.prepareCommunity()
    const owner = await seed.login('owner')
    if (Object.keys(change).length) {
      await expect(seed.cleanup()).rejects.toThrow('清理')
      expect(applied).toBe(false)
    } else {
      expect(await seed.cleanup()).toEqual({ status: 'cleaned', run })
      expect(applied).toBe(true)
      expect(() => owner.accessToken()).toThrow('已关闭')
    }
  }
})

test('外层恢复必须核对预登记身份与 Seed 绑定，不接受额外账号', async () => {
  const aliases = ['owner', 'editor', 'limited']
  const calls: string[] = []
  const execute = async (_: string, args: string[]) => {
    calls.push(args.slice(0, 2).join(' '))
    return JSON.stringify(response(args))
  }
  const wrong = createLocalSeed(environment, run, execute)
  await expect(wrong.cleanup(['owner', 'editor'])).rejects.toThrow('回收账号不符')
  expect(calls).toEqual(['user list'])
  calls.length = 0
  const recovery = createLocalSeed(environment, run, execute)
  expect(await recovery.cleanup(aliases)).toEqual({ run, status: 'cleaned' })
  expect(calls).toEqual(['user list', 'cleanup run', 'cleanup run'])
})
