/** Local fixture CLI. No target URL, database override or force option is accepted. */
import { randomBytes, randomUUID } from 'node:crypto'

import { isBusinessOperation } from '@groupher/api-sdk'

import { localTestUsersSecret, prepareLocalEnvironment } from './local-environment.ts'
import {
  cleanUserBrowsers,
  closeUserBrowsers,
  openUserBrowser,
  operateUserBrowser,
  validateUserUIOperation,
  type TUserUIKey,
  type TUserUIOperation,
  type TUserUIRole,
} from './local-test-browser.ts'
import { articleDispatchError, LocalFixtureError } from './local-test-error.ts'
import { beginArticleDispatch, createLocalArticle } from './seed/article.ts'
import { prepareCase, type ThemeLogin } from './seed/cases/prepare.ts'
import { themeSeedRoles } from './seed/cases/roles.ts'
import { ciSeedDatabase } from './seed/ci.ts'
import { createLocalComment } from './seed/comment.ts'
import { localSeedRequest, runBusinessOperation, verifySeedUser } from './seed/graphql.ts'

type TOptions = Record<string, string | boolean>
const NAME = /^[a-z][a-z0-9-]{0,39}$/
const USAGE =
  'Usage: pnpm devhub user create|login|list|grant|open|ui|browsers-clean --run <name> ... | cleanup run|close --run <name> [--apply] | communities create --run <name> --owner <alias> [--slug <slug>] | articles create --run <name> --as <alias> --community <slug> --thread post [--key <key>] [--publish]'

const UI_OPERATIONS = [
  'snapshot',
  'navigate',
  'click',
  'fill',
  'press',
  'assert-text',
  'viewport',
  'color-scheme',
  'back',
  'forward',
] as const
const UI_ROLES = [
  'button',
  'link',
  'textbox',
  'checkbox',
  'radio',
  'combobox',
  'menuitem',
  'tab',
] as const
const UI_KEYS = [
  'Enter',
  'Tab',
  'Escape',
  'ArrowDown',
  'ArrowUp',
  'ArrowLeft',
  'ArrowRight',
  'Backspace',
  'Delete',
  'Home',
  'End',
] as const

export const parseUserUIOperation = (op: string, options: TOptions): TUserUIOperation => {
  const common = new Set(['run', 'as', 'community', 'app', 'op'])
  const fieldsByOperation: Record<string, string[]> = {
    snapshot: [],
    viewport: ['preset'],
    'color-scheme': ['scheme'],
    back: [],
    forward: [],
    navigate: ['path'],
    click: ['role', 'name'],
    fill: ['role', 'name', 'value'],
    press: ['key'],
    'assert-text': ['text'],
  }
  const allowedFields = fieldsByOperation[op]
  if (!allowedFields)
    throw new Error(`Unsupported user UI operation. Allowed: ${UI_OPERATIONS.join(', ')}.`)
  const unexpected = Object.keys(options).filter(
    (key) => !common.has(key) && !allowedFields.includes(key),
  )
  if (unexpected.length > 0) throw new Error(`Unexpected UI option: --${unexpected[0]}.`)

  let operation: TUserUIOperation
  if (op === 'snapshot') {
    operation = { op }
  } else if (op === 'back' || op === 'forward') {
    operation = { op }
  } else if (op === 'color-scheme') {
    const scheme = options.scheme
    if (scheme !== 'light' && scheme !== 'dark')
      throw new Error('UI color scheme requires --scheme light|dark.')
    operation = { op, scheme }
  } else if (op === 'viewport') {
    const preset = options.preset
    if (preset !== 'desktop' && preset !== 'tablet' && preset !== 'narrow')
      throw new Error('UI viewport requires --preset desktop|tablet|narrow.')
    operation = { op, preset }
  } else if (op === 'navigate') {
    if (typeof options.path !== 'string') throw new Error('UI navigate requires --path.')
    operation = { op, path: options.path }
  } else if (op === 'click') {
    if (typeof options.role !== 'string' || typeof options.name !== 'string')
      throw new Error('UI click requires --role and --name.')
    operation = { op, role: options.role as TUserUIRole, name: options.name }
  } else if (op === 'fill') {
    if (
      typeof options.role !== 'string' ||
      typeof options.name !== 'string' ||
      typeof options.value !== 'string'
    )
      throw new Error('UI fill requires --role, --name and --value.')
    operation = {
      op,
      role: options.role as 'textbox' | 'combobox',
      name: options.name,
      value: options.value,
    }
  } else if (op === 'press') {
    if (typeof options.key !== 'string') throw new Error('UI press requires --key.')
    operation = { op, key: options.key as TUserUIKey }
  } else if (op === 'assert-text') {
    if (typeof options.text !== 'string') throw new Error('UI assert-text requires --text.')
    operation = { op, text: options.text }
  } else {
    throw new Error(`Unsupported user UI operation. Allowed: ${UI_OPERATIONS.join(', ')}.`)
  }
  validateUserUIOperation(operation)
  return operation
}

export const runCheckedUserUI = async (
  input: {
    run: string
    alias: string
    community: string
    app: 'workspace' | 'community'
    operation: TUserUIOperation
    publicRoot?: string
  },
  call: (body: Record<string, unknown>) => Promise<any>,
  operate: typeof operateUserBrowser = operateUserBrowser,
) => {
  const user = await call({
    command: 'user.check',
    alias: input.alias,
    community: input.community,
    app: input.app,
  })
  return operate(
    {
      run: input.run,
      alias: input.alias,
      community: input.community,
      login: String(user.login),
      app: input.app,
      headless: false,
      ...(input.publicRoot ? { publicRoot: input.publicRoot } : {}),
    },
    input.operation,
  )
}

export const assertLocalTestTarget = (origin: string, env: NodeJS.ProcessEnv = process.env) => {
  const url = new URL(origin)
  if (
    url.protocol !== 'http:' ||
    !['127.0.0.1', 'localhost', '[::1]'].includes(url.hostname) ||
    url.username ||
    url.password ||
    url.search ||
    url.hash ||
    url.pathname !== '/' ||
    env.CI === 'true' ||
    !['NODE_ENV', 'CLOUDFLARE_ENV', 'ENVIRONMENT', 'MIX_ENV'].every((key) =>
      ['', 'dev', 'development', 'local'].includes(env[key]?.trim().toLowerCase() || ''),
    )
  ) {
    throw new Error('Test users are available only through the local development Hub.')
  }
}

export const parseLocalTestCommand = (args: string[]): { command: string; options: TOptions } => {
  const [area, action, ...flags] = args
  const commands: Record<string, string[]> = {
    'user.create': ['run', 'alias', 'count'],
    'user.login': ['run', 'as', 'community'],
    'user.list': ['run'],
    'user.grant': [
      'run',
      'as',
      'community',
      'article',
      'scope',
      'role',
      'permissions',
      'by',
      'pending',
    ],
    'user.open': ['run', 'as', 'community', 'headless', 'app'],
    'user.ui': [
      'run',
      'as',
      'community',
      'app',
      'op',
      'path',
      'role',
      'name',
      'value',
      'key',
      'text',
      'preset',
      'scheme',
    ],
    'user.browsers-clean': ['run'],
    'cleanup.close': ['run'],
    'cleanup.run': ['run', 'apply', 'retain-unconfirmed', 'reason'],
    'communities.create': ['run', 'owner', 'slug', 'title'],
    'communities.request-destroy': ['run', 'by', 'slug'],
    'admin.invite': ['run', 'community', 'by', 'to', 'key', 'permissions'],
    'admin.accept': ['run', 'invite', 'as'],
    'admin.set-permissions': ['run', 'community', 'by', 'member', 'key', 'permissions', 'revision'],
    'admin.remove': ['run', 'community', 'by', 'member', 'key', 'revision'],
    'case.monitor-v3': ['run', 'as', 'community'],
    'case.theme-edit-permission': ['run', 'community', 'roles'],
    'case.admin-invitation-pending': ['run', 'community'],
    'case.admin-invitation-accepted': ['run', 'community'],
    'articles.create': ['run', 'as', 'community', 'thread', 'key', 'title', 'markdown', 'publish'],
    'comment.create': ['run', 'as', 'community', 'thread', 'article', 'key', 'markdown'],
    'comment.reply': ['run', 'as', 'community', 'thread', 'article', 'parent', 'key', 'markdown'],
    'home.prepare': ['run'],
    'home.observe': ['run'],
  }
  const allowed = commands[`${area}.${action}`]
  if (!allowed) throw new Error(USAGE)
  const options: TOptions = {}
  for (let i = 0; i < flags.length; i++) {
    const key = flags[i]?.slice(2)
    if (!flags[i]?.startsWith('--') || !allowed.includes(key) || Object.hasOwn(options, key))
      throw new Error(USAGE)
    if (key === 'pending' || key === 'headless' || key === 'apply' || key === 'publish')
      options[key] = true
    else {
      const value = flags[++i]
      if (value === undefined || value.startsWith('--')) throw new Error(USAGE)
      options[key] = value
    }
  }
  if (typeof options.run !== 'string' || !NAME.test(options.run))
    throw new Error('A valid --run is required (lowercase letters, digits and hyphens; max 40).')
  if (area === 'cleanup' && action === 'run' && (options['retain-unconfirmed'] || options.reason)) {
    if (
      options.apply !== true ||
      typeof options['retain-unconfirmed'] !== 'string' ||
      typeof options.reason !== 'string' ||
      !options.reason.trim() ||
      Buffer.byteLength(options.reason) > 1000
    )
      throw new Error(
        '--retain-unconfirmed requires --apply and a nonempty --reason (max 1000 bytes).',
      )
  }
  for (const key of ['as', 'alias', 'owner', 'by', 'to', 'member']) {
    if (
      options[key] !== undefined &&
      (typeof options[key] !== 'string' || !NAME.test(options[key] as string))
    )
      throw new Error(`Invalid --${key}.`)
  }
  if (area === 'user' && ['grant', 'open', 'ui', 'login'].includes(action) && !options.as)
    throw new Error('--as is required.')
  if (['open', 'ui'].includes(action) && !options.community)
    throw new Error('--community is required for Workspace.')
  if (['open', 'ui'].includes(action) && !options.app && action === 'ui')
    throw new Error('--app is required for user ui.')
  if (options.app && !['workspace', 'community'].includes(String(options.app)))
    throw new Error('--app must be workspace or community.')
  if (action === 'ui') {
    if (typeof options.op !== 'string') throw new Error('--op is required for user ui.')
    if (options.role && !UI_ROLES.includes(options.role as (typeof UI_ROLES)[number]))
      throw new Error('--role must be an allowed accessible role.')
    if (options.key && !UI_KEYS.includes(options.key as (typeof UI_KEYS)[number]))
      throw new Error('--key is not allowed.')
    parseUserUIOperation(options.op, options)
  }
  if (area === 'communities' && action === 'create' && !options.owner)
    throw new Error('--owner is required.')
  if (area === 'communities' && action === 'request-destroy' && (!options.by || !options.slug))
    throw new Error('--by and --slug are required.')
  if (area === 'case' && action === 'theme-edit-permission')
    themeSeedRoles(options.roles as string | undefined)
  if (area === 'case' && !options.community) throw new Error('--community is required.')
  if (
    area === 'admin' &&
    action === 'invite' &&
    (!options.community || !options.by || !options.to || !options.key || !options.permissions)
  )
    throw new Error('--community, --by, --to, --key and --permissions are required.')
  if (area === 'admin' && action === 'invite' && !NAME.test(String(options.key)))
    throw new Error('Invalid --key.')
  if (
    area === 'admin' &&
    action === 'accept' &&
    (!options.as || !options.invite || !NAME.test(String(options.invite)))
  )
    throw new Error('--as and a valid --invite are required.')
  if (area === 'admin' && ['set-permissions', 'remove'].includes(action)) {
    if (
      !options.community ||
      !options.by ||
      !options.member ||
      !options.key ||
      !NAME.test(String(options.key))
    )
      throw new Error('--community, --by, --member and a valid --key are required.')
    if (action === 'set-permissions' && !options.permissions)
      throw new Error('--permissions is required.')
    if (
      options.revision &&
      (!/^[1-9]\d*$/.test(String(options.revision)) ||
        !Number.isSafeInteger(Number(options.revision)))
    )
      throw new Error('--revision must be a positive integer.')
  }
  if (area === 'articles') {
    if (!options.as || !options.community)
      throw new Error('--as and --community are required for Article fixtures.')
    if (options.thread !== 'post')
      throw new Error('Article fixtures currently require --thread post.')
    if (options.key && !NAME.test(String(options.key))) throw new Error('Invalid --key.')
  }
  if (area === 'comment') {
    if (
      !options.as ||
      !options.community ||
      !options.thread ||
      !options.article ||
      !options.key ||
      !options.markdown ||
      (action === 'reply' && !options.parent)
    )
      throw new Error(
        'Comment fixtures require --as, --community, --thread, --article, --key and --markdown; replies also require --parent.',
      )
    if (
      !NAME.test(String(options.key)) ||
      !/^[1-9]\d*$/.test(String(options.article)) ||
      (options.parent && !/^[1-9]\d*$/.test(String(options.parent)))
    )
      throw new Error('Invalid comment fixture key or inner ID.')
  }
  if (action === 'grant') {
    const scopes = [options.community, options.article, options.scope].filter(Boolean)
    if (scopes.length !== 1 || (options.scope && options.scope !== 'global'))
      throw new Error('Choose exactly one of --community, --article or --scope global.')
    if (options.role) {
      if (
        options.role !== 'lord' ||
        !options.community ||
        options.permissions ||
        options.by ||
        options.pending
      )
        throw new Error(
          '--role lord requires only --community; it cannot be mixed with ordinary permissions.',
        )
    } else if (
      typeof options.permissions !== 'string' ||
      ((options.community || options.article) && !options.by)
    ) {
      throw new Error(
        'Ordinary grants require --permissions and --by (the registered manager alias).',
      )
    }
  }
  return {
    command:
      area === 'case'
        ? `case.${action}`
        : area === 'home'
          ? `home.${action}`
          : area === 'comment'
            ? `comment.${action}`
            : area === 'admin'
              ? `admin.${action}`
              : area === 'user'
                ? `user.${action}`
                : area === 'cleanup'
                  ? `cleanup.${action}`
                  : area === 'articles'
                    ? 'article.create'
                    : `community.${action}`,
    options,
  }
}

/** Resolve Phoenix from this Hub's snapshot without permitting a remote fixture destination. */
export const localFixtureEndpoint = (services: Array<{ id: string; localUrl?: string | null }>) => {
  const phoenix = services.find((service) => service.id === 'phoenix')
  if (!phoenix?.localUrl) throw new Error('The current Hub did not provide a Phoenix endpoint.')
  const url = new URL(phoenix.localUrl)
  if (url.protocol !== 'http:' || url.hostname !== '127.0.0.1' || !url.port)
    throw new Error('The Phoenix fixture endpoint must be an explicit loopback address.')
  return new URL('/seed/users', url).toString()
}

/** Read the exact sibling domain assigned by the current Hub to Auth and the app. */
export const localPublicRoot = (
  services: Array<{ id: string; url?: string | null }>,
  app: 'workspace' | 'community',
) => {
  const authUrl = services.find((service) => service.id === 'auth')?.url
  const appUrl = services.find((service) => service.id === app)?.url
  if (!authUrl || !appUrl) throw new Error('The current Hub did not provide local browser URLs.')
  const auth = new URL(authUrl)
  const appOrigin = new URL(appUrl)
  const root = auth.hostname.startsWith('auth.') ? auth.hostname.slice(5) : ''
  if (
    auth.protocol !== 'https:' ||
    appOrigin.protocol !== 'https:' ||
    auth.port ||
    appOrigin.port ||
    !/^groupher(?:-[a-z0-9]+(?:-[a-z0-9]+)*)?\.localhost$/.test(root) ||
    appOrigin.hostname !== `${app === 'workspace' ? 'ws' : app}.${root}`
  )
    throw new Error('Browser URLs do not belong to one local environment.')
  return root
}

export const runLocalTestCommand = async (
  args: string[],
  checkHub: () => Promise<unknown>,
  origin: string,
  sdk = false,
  onThemeLogin?: ThemeLogin,
): Promise<unknown> => {
  const ciSeed = sdk && process.env.CI === 'true'
  if (ciSeed) ciSeedDatabase()
  else assertLocalTestTarget(origin)
  const { command, options } = parseLocalTestCommand(args)
  if (!sdk && options.roles !== undefined)
    throw new Error(
      '--roles requires pnpm seed case theme-edit-permission; the legacy Hub entrypoint does not support role selection.',
    )
  const status = (await checkHub()) as Array<{
    id: string
    status: string
    url?: string | null
    localUrl?: string | null
  }>
  if (command === 'user.browsers-clean') {
    await cleanUserBrowsers(String(options.run))
    return { cleaned: true }
  }
  const app = options.app === 'community' ? 'community' : 'workspace'
  const required =
    command === 'home.observe'
      ? ['phoenix']
      : command === 'home.prepare'
      ? ciSeed
        ? ['phoenix']
        : ['phoenix', 'auth', 'assets-hub']
      : command === 'article.create'
        ? ['phoenix', 'auth', 'community']
        : command === 'comment.create' || command === 'comment.reply'
          ? ['phoenix', 'auth', 'community']
          : command === 'user.open'
            ? ['phoenix', 'auth', app]
            : command === 'user.ui'
              ? ['phoenix', app]
              : ['phoenix']
  for (const id of required) {
    if (!status.some((service) => service.id === id && service.status === 'running'))
      throw new Error(`Start ${id} through pnpm devhub start ${id} first.`)
  }
  const state = await prepareLocalEnvironment()
  const phoenix = new URL('/graphql', localFixtureEndpoint(status))
  const call = async (body: Record<string, unknown>): Promise<any> => {
    if (sdk)
      return localSeedRequest(phoenix, localTestUsersSecret(state), String(options.run), body)
    const result = await fetch(localFixtureEndpoint(status), {
      method: 'POST',
      headers: {
        'Content-Type': 'application/json',
        'X-Groupher-Local-Test': localTestUsersSecret(state),
      },
      body: JSON.stringify({ run: options.run, ...body }),
      redirect: 'error',
      signal: AbortSignal.timeout(120_000),
    })
    if (result.status === 404)
      throw new Error(
        'Development fixture route is unavailable. Restart Phoenix through Dev Hub after updating it.',
      )
    const payload = await result.json()
    if (!result.ok) {
      const code = typeof payload.error === 'string' ? payload.error : String(result.status)
      const details =
        payload.details && typeof payload.details === 'object' && !Array.isArray(payload.details)
          ? payload.details
          : undefined
      const recoveryCode = [
        'local_test_article_recovery_required',
        'local_test_article_pending',
        'local_test_terminal_evidence_unavailable',
      ].includes(code)
      throw new LocalFixtureError(code, recoveryCode ? { ...details, run: options.run } : details)
    }
    return payload.data
  }
  const userToken = () => {
    if (!process.env.GROUPHER_USER_TOKEN)
      throw new Error('Set GROUPHER_USER_TOKEN from pnpm seed user login.')
    return process.env.GROUPHER_USER_TOKEN
  }
  if (command === 'case.monitor-v3') {
    if (!options.as || !options.community)
      throw new Error('Monitor case requires --as and --community.')
    return call({ command, alias: options.as, community: options.community })
  }
  if (sdk && command.startsWith('case.'))
    return prepareCase(
      command,
      String(options.run),
      String(options.community),
      phoenix,
      call,
      options.roles as string | undefined,
      onThemeLogin,
    )
  if (sdk && isBusinessOperation(command)) {
    const input: Record<string, unknown> = { ...options }
    if (options.revision !== undefined) input.revision = Number(options.revision)
    if (options.permissions !== undefined)
      input.permissions = Object.fromEntries(
        String(options.permissions)
          .split(',')
          .map((s) => s.trim())
          .filter(Boolean)
          .map((s) => [s, true]),
      )
    return runBusinessOperation(command, input, userToken(), phoenix, call)
  }
  if (command === 'user.create') {
    const count = options.count === undefined ? 1 : Number(options.count)
    if (!Number.isSafeInteger(count) || count < 1 || count > 30)
      throw new Error('--count must be between 1 and 30.')
    const created = []
    for (let i = 1; i <= count; i++) {
      const name =
        count === 1
          ? options.alias || `user-${randomBytes(3).toString('hex')}`
          : `${options.alias || 'user'}-${i}`
      if (!NAME.test(String(name))) throw new Error('Generated alias exceeds 40 characters.')
      created.push(await call({ command, alias: name }))
    }
    return created
  }
  if (command === 'user.login') {
    const session = await call({
      command,
      alias: options.as,
      community: options.community,
      app: 'community',
    })
    return {
      login: session.login,
      accessToken: session.accessToken,
      accessExpiresAt: session.accessExpiresAt,
    }
  }
  if (command === 'comment.create' || command === 'comment.reply') {
    const token = process.env.GROUPHER_USER_TOKEN
    if (!token) throw new Error('Set GROUPHER_USER_TOKEN from pnpm seed user login.')
    const publicRoot = ciSeed ? 'groupher.localhost' : localPublicRoot(status, 'community')
    const input = { ...options, alias: options.as }
    const prepared = await call({ ...input, command: 'comment.prepare' })
    return createLocalComment(
      prepared,
      token,
      new URL('/graphql', localFixtureEndpoint(status)),
      publicRoot,
      (result) => call({ ...input, ...result, command: 'comment.record' }),
    )
  }
  if (command === 'article.create') {
    const token = sdk
      ? userToken()
      : (
          await call({
            command: 'user.login',
            alias: options.as,
            community: options.community,
            app: 'community',
          })
        ).accessToken
    const publicRoot = ciSeed ? 'groupher.localhost' : localPublicRoot(status, 'community')
    const input = { ...options, alias: options.as }
    const prepared = await call({ ...input, command: 'article.prepare', protocol: 2 })
    if (prepared.existing) {
      await verifySeedUser(phoenix, token, prepared.existing.ownerLogin)
      return prepared.existing
    }
    const attemptId = randomUUID()
    let dispatchAttempted = false
    try {
      let recorded: unknown
      await createLocalArticle(
        publicRoot,
        phoenix,
        token,
        prepared,
        async () => {
          dispatchAttempted = true
          await beginArticleDispatch(call, {
            ...input,
            command: 'article.begin',
            commandId: prepared.command.commandId,
            attemptId,
          })
        },
        async (created) => {
          recorded = await call({ ...input, ...created, command: 'article.record' })
        },
      )
      return recorded
    } catch (error) {
      throw articleDispatchError(error, options.run, dispatchAttempted)
    }
  }
  if (command === 'user.open') {
    const user = await call({
      command: 'user.check',
      alias: options.as,
      community: options.community,
      app,
    })
    return openUserBrowser({
      run: String(options.run),
      alias: String(options.as),
      community: String(options.community),
      login: user.login,
      app,
      headless: options.headless === true,
      publicRoot: localPublicRoot(status, app),
    })
  }
  if (command === 'user.ui') {
    const operation = parseUserUIOperation(String(options.op), options)
    return runCheckedUserUI(
      {
        run: String(options.run),
        alias: String(options.as),
        community: String(options.community),
        app,
        operation,
        publicRoot: localPublicRoot(status, app),
      },
      call,
    )
  }
  if (command === 'cleanup.close') {
    const result = await call({ command })
    await cleanUserBrowsers(String(options.run))
    return result
  }
  if (command === 'cleanup.run') {
    const result = await call({
      command,
      apply: options.apply === true,
      ...(options['retain-unconfirmed']
        ? { 'retain-unconfirmed': options['retain-unconfirmed'], reason: options.reason }
        : {}),
    })
    if (options.apply === true && result.status === 'cleaned')
      await cleanUserBrowsers(String(options.run))
    else if (options.apply === true && result.status === 'partial')
      await closeUserBrowsers(String(options.run))
    return result
  }
  const body: Record<string, unknown> = { ...options, command, alias: options.as }
  if (options.revision !== undefined) body.revision = Number(options.revision)
  delete body.as
  if (options.permissions !== undefined)
    body.permissions = Object.fromEntries(
      String(options.permissions)
        .split(',')
        .map((s) => s.trim())
        .filter(Boolean)
        .map((action) => [action, true]),
    )
  if (command === 'community.create')
    body.slug ||= `lt-${String(options.run).slice(0, 12)}-${randomBytes(3).toString('hex')}`
  return call(body)
}
