import { execFileSync } from 'node:child_process'
import { constants } from 'node:fs'
import { copyFile, mkdir, readFile, writeFile } from 'node:fs/promises'
import path from 'node:path'
import { pathToFileURL } from 'node:url'

const root = path.resolve(import.meta.dirname, '../../..')
const observerImport = "import { observeIconBundle } from '../icons/scripts/bundle-build-plugin.ts'"
const hosts = [
  ['landing', 'app.config.ts'],
  ['widget', 'vite.config.ts'],
  ['inspire-me', 'app.config.ts'],
]

/** Adds only the diagnostic observer, leaving the baseline's existing plugins intact. */
export function withBundleObserver(source, host) {
  const call = `observeIconBundle('${host}')`
  if (source.includes(observerImport) && source.includes(call)) return source
  if (source.includes('observeIconBundle')) {
    throw new Error(`Unrecognized ${host} observability setup in baseline`)
  }
  const marker = /^  plugins: \[(\n)?/gm
  if ([...source.matchAll(marker)].length !== 1) {
    throw new Error(`Cannot locate one production plugin list in baseline ${host}`)
  }
  const config = source.replace(
    marker,
    (_match, lineBreak) => `  plugins: [\n    ${call},\n${lineBreak ? '' : '    '}`,
  )
  return `${observerImport}\n${config}`
}

async function main() {
  const [checkout, baseSha] = process.argv.slice(2)
  if (!checkout || !/^[a-f0-9]{40}$/.test(baseSha ?? '')) {
    throw new Error('Expected baseline checkout path and exact pull request base SHA')
  }
  const base = path.resolve(checkout)
  if (!base.startsWith(path.join(root, '.playwright') + path.sep)) {
    throw new Error('Prepare the baseline in a private checkout under .playwright/')
  }
  const git = (...args) => execFileSync('git', args, { cwd: base, encoding: 'utf8' }).trim()
  if (git('rev-parse', '--show-toplevel') !== base || git('rev-parse', 'HEAD') !== baseSha) {
    throw new Error('Baseline checkout does not match the pull request base SHA')
  }
  if (git('status', '--porcelain', '--untracked-files=all')) {
    throw new Error('Baseline must be clean before applying measurement instrumentation')
  }

  const scripts = path.join(base, 'frontend/icons/scripts')
  await mkdir(scripts, { recursive: true })
  for (const file of ['bundle-build.mjs', 'snapshot.mjs']) {
    await copyFile(path.join(import.meta.dirname, file), path.join(scripts, file))
  }
  const observer = 'bundle-build-plugin.ts'
  try {
    await copyFile(
      path.join(import.meta.dirname, observer),
      path.join(scripts, observer),
      constants.COPYFILE_EXCL,
    )
  } catch (error) {
    if (error.code !== 'EEXIST') throw error
  }

  for (const [host, config] of hosts) {
    const filename = path.join(base, 'frontend', host, config)
    const source = await readFile(filename, 'utf8')
    const instrumented = withBundleObserver(source, host)
    if (source !== instrumented) await writeFile(filename, instrumented)
  }

  // Widget checks its Vite config with tsc and the observer import names its extension.
  const widgetTsConfig = path.join(base, 'frontend/widget/tsconfig.json')
  const typescript = JSON.parse(await readFile(widgetTsConfig, 'utf8'))
  if (typescript.compilerOptions.allowImportingTsExtensions !== true) {
    typescript.compilerOptions.allowImportingTsExtensions = true
    await writeFile(widgetTsConfig, `${JSON.stringify(typescript, null, 2)}\n`)
  }
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) await main()
