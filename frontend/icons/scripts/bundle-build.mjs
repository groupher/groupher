import { execFileSync, spawn } from 'node:child_process'
import { constants, existsSync } from 'node:fs'
import { cp, mkdir, open, readFile, readdir, writeFile } from 'node:fs/promises'
import path from 'node:path'
import { parseArgs } from 'node:util'

import { sha256 } from './bundle-evidence.mjs'
import { captureSnapshot } from './snapshot.mjs'

const root = path.resolve(import.meta.dirname, '../../..')
const hosts = ['community', 'workspace', 'landing', 'apply', 'widget', 'inspire-me']
const options = parseArgs({
  options: {
    out: { type: 'string' },
    host: { type: 'string', multiple: true },
    zero: { type: 'boolean' },
  },
}).values
if (!options.out) throw new Error('Set --out to a new diagnostics directory under .playwright/')
const target = path.resolve(options.out)
if (!target.startsWith(path.join(root, '.playwright') + path.sep)) {
  throw new Error('Build artifacts contain internal module paths. Store them under .playwright/.')
}
const selected = options.host ?? hosts
if (new Set(selected).size !== selected.length || selected.some((host) => !hosts.includes(host))) {
  throw new Error(`Expected distinct hosts from ${hosts.join(', ')}`)
}

await mkdir(path.dirname(target), { recursive: true })
await mkdir(target)
const before = captureSnapshot(root)
await writeFile(path.join(target, 'source-snapshot-before.json'), snapshotJson(before))
await mkdir(path.join(target, 'artifacts'))
for (const host of selected) {
  const log = await open(path.join(target, `build-${host}.log`), 'wx')
  console.log(`Building ${host}`)
  try {
    await new Promise((resolve, reject) => {
      const command = spawn('pnpm', ['run', `build:prod:${host}`], {
        cwd: root,
        env: {
          ...process.env,
          ICONS_BUNDLE_BUILD_DIR: path.join(target, 'build', host),
          ICONS_BUNDLE_ZERO_REFERENCE: options.zero ? '1' : '0',
        },
        stdio: ['ignore', log.fd, log.fd],
      })
      command.once('error', reject)
      command.once('exit', (code, signal) => {
        if (code === 0) resolve()
        else reject(new Error(`Build ${host} exited with ${code ?? signal}. See build-${host}.log`))
      })
    })
  } finally {
    await log.close()
  }
  const built = host === 'widget' ? 'dist' : '.cloudflare/output'
  await cp(path.join(root, 'frontend', host, built), path.join(target, 'artifacts', host), {
    mode: constants.COPYFILE_FICLONE,
    recursive: true,
    force: false,
    errorOnExist: true,
  })
}

const releaseGenerator = path.join(root, 'frontend/icons/distribution/build.mjs')
if (existsSync(releaseGenerator)) {
  const directory = path.join(target, 'artifacts/icons-distribution')
  execFileSync(process.execPath, [releaseGenerator, directory], { cwd: root, stdio: 'inherit' })
  const files = await readdir(directory, { recursive: true, withFileTypes: true })
  const assets = await Promise.all(
    files.filter((file) => file.isFile()).map(async (file) => {
      const absolute = path.join(file.parentPath, file.name)
      return ['/' + path.relative(directory, absolute), sha256(await readFile(absolute))]
    }),
  )
  assets.sort(([left], [right]) => left.localeCompare(right, 'en'))
  await writeFile(path.join(target, 'artifacts/icons-distribution.json'), JSON.stringify(Object.fromEntries(assets)))
}

const after = captureSnapshot(root)
await writeFile(path.join(target, 'source-snapshot.json'), snapshotJson(after))
if (before.snapshotId !== after.snapshotId) {
  throw new Error(
    'Build inputs changed while measuring; inspect both snapshots and sample stable inputs again',
  )
}

function snapshotJson(snapshot) {
  return `${JSON.stringify(
    {
      ...snapshot,
      files: Object.fromEntries(snapshot.files),
      deleted: [...snapshot.deleted],
    },
    null,
    2,
  )}\n`
}
