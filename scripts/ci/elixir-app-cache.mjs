// 应用缓存核对编译输入、工具链与环境。dev/test 排除普通运行时测试脚本，Mix 编译照常执行。
// dev 的未知脚本加载链保留全部输入；test v2 身份保持不变。
import { execFileSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import {
  existsSync,
  lstatSync,
  readFileSync,
  readdirSync,
  rmSync,
  statSync,
  utimesSync,
  writeFileSync,
} from 'node:fs'
import path from 'node:path'
import { fileURLToPath } from 'node:url'

const digest = (value) => createHash('sha256').update(value).digest('hex')
// Mix 编译 lib/test 的 .ex，普通 ExUnit 脚本由 mix test 在运行时加载。
const runtimeTest = (file) =>
  /^backend\/api\/test\/(?:.+\/)?[^/]+_test\.exs$/.test(file) &&
  !/\/(?:support|fixtures|helpers?)\//.test(file)

/** 计算完整后端编译输入、工具链和环境的内容身份，不输出环境原值。 */
export function inputs(root, env = process.env, toolchain) {
  const mixEnv = env.MIX_ENV ?? 'dev'
  if (!['dev', 'test'].includes(mixEnv)) throw new Error('应用缓存仅支持 MIX_ENV=dev 或 test')
  for (const key of ['MIX_BUILD_PATH', 'MIX_DEPS_PATH']) {
    if (env[key]) throw new Error(`应用缓存不支持自定义 ${key}`)
  }
  const files = execFileSync(
    'git',
    ['ls-files', '-z', '--cached', '--others', '--exclude-standard', 'backend/api'],
    { cwd: root, encoding: 'utf8' },
  )
    .split('\0')
    .filter(Boolean)
    .sort()
  const variables = new Set([
    'MIX_ENV',
    'MIX_TARGET',
    'MIX_BUILD_PATH',
    'MIX_DEPS_PATH',
    'ERL_COMPILER_OPTIONS',
    'ELIXIR_ERL_OPTIONS',
    'ERL_FLAGS',
    'CI',
    'GITHUB_ACTIONS',
    'GROUPHER_E2E_SEED',
  ])
  let includeTests = false
  const scriptInputs = []
  const scriptFiles = []
  const allEntries = files.map((file) => {
    const target = path.join(root, file)
    if (!lstatSync(target).isFile()) throw new Error(`缓存输入必须为普通文件：${file}`)
    const content = readFileSync(target)
    const hash = digest(content)
    // 编译模块或配置显式引用测试脚本时，保守保留全部脚本身份。
    if (
      !includeTests &&
      /^(?:backend\/api\/(?:lib|test)\/.*\.ex|backend\/api\/config\/.*\.exs|backend\/api\/mix\.exs)$/.test(
        file,
      ) &&
      /(?:[a-zA-Z0-9*]\w*_test\.exs|\*\.exs)/.test(content.toString())
    )
      includeTests = true
    if (
      mixEnv === 'dev' &&
      /^(?:backend\/api\/(?:lib|test\/support|dev)\/.*\.ex|backend\/api\/config\/.*\.exs|backend\/api\/mix\.exs)$/.test(
        file,
      ) &&
      /(?:external_resource|require_file|compile_file|eval_file|\b(?:File|Path|Code)\b|:file\b|elixirc_exts)/.test(
        content.toString(),
      )
    )
      scriptInputs.push({ file, content: content.toString() })
    if (mixEnv === 'dev' && /\.exs?$/.test(file) && !runtimeTest(file)) {
      scriptFiles.push({ file, hash })
    }
    // DB_NAME 和运行 ID 只用于隔离运行时配置，不参与编译缓存身份。
    for (const match of content
      .toString()
      .matchAll(/System\.(?:get_env|fetch_env!)\s*\(\s*"([A-Z][A-Z0-9_]*)"/g))
      variables.add(match[1])
    return { file, hash }
  })
  if (mixEnv === 'dev' && !includeTests && scriptInputs.length) {
    try {
      const result = JSON.parse(
        execFileSync('elixir', [path.join(import.meta.dirname, 'elixir-script-inputs.exs')], {
          input: Buffer.from(
            JSON.stringify({ root, sources: scriptInputs, scripts: scriptFiles }),
            'utf8',
          ),
          encoding: 'utf8',
          maxBuffer: 1024 * 1024,
        }),
      )
      includeTests = result.safe !== true
    } catch {
      // 无法解析或确认脚本依赖时保留全部输入，不签收排除。
      includeTests = true
    }
  }
  const entries = includeTests ? allEntries : allEntries.filter(({ file }) => !runtimeTest(file))
  variables.delete('DB_NAME')
  variables.delete('GITHUB_RUN_ID')
  const environment = Object.fromEntries(
    [...variables].sort().map((key) => [key, env[key] ?? null]),
  )
  const identity = {
    version: 2,
    root,
    platform: process.platform,
    arch: process.arch,
    toolchain:
      toolchain ??
      execFileSync(
        'elixir',
        [
          '--erl',
          '+S 1:1',
          '-e',
          'IO.inspect({System.version(), :erlang.system_info(:otp_release), :erlang.system_info(:version), :erlang.system_info(:system_architecture)})',
        ],
        { encoding: 'utf8' },
      ).trim(),
    environment,
    entries,
  }
  return {
    mixEnv,
    version: identity.version,
    entries,
    key: digest(JSON.stringify(identity)),
  }
}

/** 定位本树专属的应用缓存，拒绝跨目录符号链接。 */
export function cachePaths(root, mixEnv = 'dev') {
  if (!['dev', 'test'].includes(mixEnv)) throw new Error('应用缓存环境无效')
  const app = path.join(root, 'backend/api/_build', mixEnv, 'lib/groupher_server')
  for (let candidate = app; candidate !== root; candidate = path.dirname(candidate)) {
    if (existsSync(candidate) && lstatSync(candidate).isSymbolicLink())
      throw new Error('应用缓存目录不得为符号链接')
  }
  return { app, manifest: path.join(app, '.ci-inputs.json') }
}

/** 仅在内容身份和编译产物完整时还原输入时间；失配删除应用后正常编译。 */
export function restore(root, current) {
  const { app, manifest } = cachePaths(root, current.mixEnv)
  let saved
  try {
    saved = JSON.parse(readFileSync(manifest, 'utf8'))
  } catch {
    /* 缺失或损坏缓存走正常编译。 */
  }
  if (
    !Array.isArray(saved?.entries) ||
    !Array.isArray(saved?.beams) ||
    saved.entries.some(
      (entry) => !entry || typeof entry.file !== 'string' || typeof entry.hash !== 'string',
    )
  )
    saved = undefined
  const beams = existsSync(path.join(app, 'ebin'))
    ? readdirSync(path.join(app, 'ebin'))
        .filter((file) => file.endsWith('.beam'))
        .sort()
    : []
  if (
    !existsSync(path.join(app, '.mix/compile.elixir')) ||
    !beams.length ||
    JSON.stringify(
      beams.map((file) => ({ file, hash: digest(readFileSync(path.join(app, 'ebin', file))) })),
    ) !== JSON.stringify(saved?.beams) ||
    saved?.version !== current.version ||
    saved?.key !== current.key ||
    JSON.stringify(saved?.entries?.map(({ file, hash }) => ({ file, hash }))) !==
      JSON.stringify(current.entries)
  ) {
    rmSync(app, { recursive: true, force: true })
    return false
  }
  if (
    saved.entries.some(
      ({ mtimeMs }) => !Number.isFinite(mtimeMs) || mtimeMs < 0 || mtimeMs > 8.64e15,
    )
  ) {
    rmSync(app, { recursive: true, force: true })
    return false
  }
  for (const { file, mtimeMs } of saved.entries) {
    if (!/\.(?:exs?|eex|heex|json|po|pot)$/.test(file) && !file.endsWith('/mix.lock')) continue
    const target = path.join(root, file)
    utimesSync(target, statSync(target).atime, new Date(mtimeMs))
  }
  return true
}

/** 成功编译后保存输入时间和 BEAM 清单，供下一次精确命中验证。 */
export function record(root, current) {
  const { app, manifest } = cachePaths(root, current.mixEnv)
  if (!existsSync(path.join(app, '.mix/compile.elixir')))
    throw new Error('成功的 Mix 编译清单缺失，不保存应用缓存')
  writeFileSync(
    manifest,
    JSON.stringify({
      ...current,
      beams: readdirSync(path.join(app, 'ebin'))
        .filter((file) => file.endsWith('.beam'))
        .sort()
        .map((file) => ({ file, hash: digest(readFileSync(path.join(app, 'ebin', file))) })),
      entries: current.entries.map((entry) => ({
        ...entry,
        mtimeMs: statSync(path.join(root, entry.file)).mtimeMs,
      })),
    }),
  )
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const root = execFileSync('git', ['rev-parse', '--show-toplevel'], { encoding: 'utf8' }).trim()
  const current = inputs(root)
  switch (process.argv[2]) {
    case 'key':
      console.log(current.key)
      break
    case 'restore':
      console.log(
        `Elixir application cache: ${restore(root, current) ? 'validated' : 'cold compile'}`,
      )
      break
    case 'record':
      record(root, current)
      console.log('Elixir application cache: recorded')
      break
    default:
      throw new Error('用法：elixir-app-cache.mjs key|restore|record')
  }
}
