import { execFile } from 'node:child_process'
import { promisify } from 'node:util'

import type { LocalEnvironment } from '../environment/local.ts'

type Environment = Pick<LocalEnvironment, 'root' | 'instanceId' | 'assertCurrent'>
type Account = { alias: string; login: string }
export type SeedSession = Account & {
  run: string
  instanceId: string
  accessToken: () => string
}

const exec = promisify(execFile)
const validName = (name: string) => /^[a-z][a-z0-9-]{0,39}$/.test(name)

async function invoke(root: string, args: string[], token?: string) {
  const env = { ...process.env }
  delete env.GROUPHER_USER_TOKEN
  if (token) env.GROUPHER_USER_TOKEN = token
  // 与 Playwright 走同一个 Seed 入口，避免受监督的 Bun 子进程再经 pnpm 解析运行时。
  const { stdout } = await exec(
    process.execPath,
    ['local/dev-hub/src/server/cli.ts', 'seed', ...args],
    {
      cwd: root,
      env,
      timeout: 120_000,
      maxBuffer: 2 * 1024 * 1024,
    },
  )
  return stdout
}

function account(value: unknown, alias: string): Account {
  const user = value as { alias?: string; login?: string; status?: string }
  if (
    user?.alias !== alias ||
    user.status !== 'active' ||
    typeof user.login !== 'string' ||
    !user.login.trim()
  ) {
    throw new Error('Seed 身份不符')
  }
  return { alias, login: user.login }
}

/** 每轮持有独立 run 和社区，所有写入通过当前 checkout 的 Seed CLI 执行。 */
export function createLocalSeed(environment: Environment, run: string, execute = invoke) {
  if (!validName(run) || run === 'home') throw new Error('Seed run 无效')
  const users = new Map<string, Account>()
  const sessions = new Set<SeedSession>()

  const request = async (args: string[], status = 'completed', token?: string) => {
    const command = args.slice(0, 2).join(' ')
    await environment.assertCurrent()
    let envelope
    try {
      const output = await execute(environment.root, [...args, '--run', run, '--json'], token)
      envelope = JSON.parse(output)
    } catch {
      // 登录输出和子进程异常可能携带凭据，禁止转发原文。
      throw new Error(`Seed ${command} 执行失败`)
    }
    if (
      envelope?.environment !== environment.root ||
      envelope.run !== run ||
      envelope.command !== command ||
      envelope.status !== status ||
      !envelope.result ||
      typeof envelope.result !== 'object' ||
      (envelope.result.status !== undefined && envelope.result.status !== status)
    ) {
      throw new Error(`Seed ${command} 响应不符`)
    }
    return envelope.result
  }

  const remember = (user: Account) => {
    const previous = users.get(user.alias)
    if (previous && previous.login !== user.login) throw new Error('Seed 账号绑定变化')
    users.set(user.alias, user)
    return user.alias
  }

  return {
    run,
    async prepareCommunity() {
      if (run.length > 30) throw new Error('Seed 社区 slug 超长')
      const result = await request(['case', 'theme-edit-permission', '--community', run])
      if (result.community?.slug !== run) throw new Error('Seed 社区不符')
      const profiles = ['owner', 'editor', 'limited'].map((alias) => account(result[alias], alias))
      profiles.forEach(remember)
      return { community: run, owner: 'owner' }
    },
    async createUser(alias: string) {
      if (!validName(alias)) throw new Error('Seed 用户别名无效')
      const result = await request(['user', 'create', '--alias', alias])
      if (!Array.isArray(result) || result.length !== 1) throw new Error('Seed 用户数量不符')
      return remember(account(result[0], alias))
    },
    async login(alias: string) {
      const user = users.get(alias)
      if (!user) throw new Error('Seed 用户不属于本轮')
      const result = await request(['user', 'login', '--as', alias, '--community', run])
      const token = result.accessToken
      if (
        result.login !== user.login ||
        typeof token !== 'string' ||
        !/^[a-zA-Z0-9._~-]+$/.test(token) ||
        !Number.isFinite(Date.parse(result.accessExpiresAt)) ||
        Date.parse(result.accessExpiresAt) <= Date.now()
      ) {
        throw new Error('Seed 登录身份或有效期不符')
      }
      const session = Object.freeze({
        ...user,
        run,
        instanceId: environment.instanceId,
        accessToken: () => {
          if (!sessions.has(session)) throw new Error('Seed 会话已关闭')
          return token
        },
      })
      sessions.add(session)
      return session
    },
    async publishPost(session: SeedSession, key: string, title: string, markdown: string) {
      if (!sessions.has(session) || session.alias !== 'owner' || !validName(key))
        throw new Error('Seed 发布身份或操作键不符')
      const result = await request(
        [
          'article',
          'create',
          '--as',
          session.alias,
          '--community',
          run,
          '--thread',
          'post',
          '--key',
          key,
          '--title',
          title,
          '--markdown',
          markdown,
          '--publish',
        ],
        'completed',
        session.accessToken(),
      )
      if (
        result.ownerLogin !== session.login ||
        result.community !== run ||
        result.key !== key ||
        result.thread !== 'post' ||
        result.publish !== true ||
        !result.articleId ||
        !result.snapshotId
      ) {
        throw new Error('Seed 文章归属不符')
      }
      return { articleId: result.articleId, snapshotId: result.snapshotId }
    },
    async cleanup(expectedAliases?: readonly string[], interrupted = false) {
      // 子进程退出后，外层只能按已登记的别名和本轮绑定重新核对。
      if (expectedAliases) {
        if (
          users.size ||
          !expectedAliases.length ||
          new Set(expectedAliases).size !== expectedAliases.length ||
          !expectedAliases.every(validName)
        )
          throw new Error('Seed 回收范围无效')
        const list = await request(['user', 'list'])
        if (
          !Array.isArray(list) ||
          (!interrupted && list.length !== expectedAliases.length) ||
          list.some((user: Account) => !expectedAliases.includes(user.alias))
        )
          throw new Error('Seed 回收账号不符')
        for (const alias of expectedAliases) {
          const matches = list.filter((item: Account) => item.alias === alias)
          if (interrupted && !matches.length) continue
          if (matches.length !== 1) throw new Error('Seed 回收账号不符')
          const user = matches[0]
          if (
            interrupted &&
            user.status === 'closed' &&
            typeof user.login === 'string' &&
            user.login
          )
            remember({ alias, login: user.login })
          else remember(account(user, alias))
        }
      }
      const preview = await request(['cleanup', 'run'], 'report')
      if (
        !Array.isArray(preview.blockers) ||
        preview.blockers.length ||
        !Array.isArray(preview.accounts_retained) ||
        preview.accounts_retained.length !== users.size ||
        !Array.isArray(preview.communities_retained) ||
        preview.communities_retained.length > 1 ||
        (!interrupted && preview.communities_retained.length !== 1) ||
        preview.communities_retained.some((item: { slug: string }) => item.slug !== run) ||
        !Array.isArray(preview.article_fixtures_retained) ||
        preview.article_fixtures_retained.some(
          (item: { status: string }) => item.status !== 'confirmed',
        ) ||
        !Array.isArray(preview.communities_to_archive) ||
        preview.communities_to_archive.some((item: { slug: string }) => item.slug !== run)
      ) {
        throw new Error('Seed 清理预览受阻')
      }
      if (!users.size) {
        if (
          preview.communities_retained.length ||
          preview.communities_to_archive.length ||
          preview.article_fixtures_retained.length ||
          !Array.isArray(preview.comment_fixtures_retained) ||
          preview.comment_fixtures_retained.length
        )
          throw new Error('Seed 空运行存在未确认资源')
        return { status: 'cleaned', run }
      }
      for (const user of users.values()) {
        if (
          !preview.accounts_retained.some(
            (item: Account) => item.alias === user.alias && item.login === user.login,
          )
        )
          throw new Error('Seed 清理身份不符')
      }
      sessions.clear()
      const result = await request(['cleanup', 'run', '--apply'], 'cleaned')
      if (
        !Array.isArray(result.errors) ||
        result.errors.length ||
        !Array.isArray(result.blockers) ||
        result.blockers.length ||
        !Array.isArray(result.communities_to_archive) ||
        result.communities_to_archive.length
      )
        throw new Error('Seed 清理未完成')
      return { status: 'cleaned', run }
    },
    close() {
      sessions.clear()
    },
  }
}
