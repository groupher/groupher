import { execFileSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import { fileURLToPath, pathToFileURL } from 'node:url'

const repository = fileURLToPath(new URL('../../../', import.meta.url))
const resources = [
  'frontend/icons/site',
  'frontend/icons/logos',
  'frontend/icons/artwork',
  'frontend/icons/providers',
  'frontend/icons/generated/svg',
  'frontend/icons/generated/react/site/LICENSE.txt',
  'frontend/icons/iconhub',
  'frontend/icons/scripts/generate-iconhub.mjs',
  'frontend/icons/scripts/logo-svg.mjs',
  'frontend/icons/distribution/build.mjs',
  'frontend/icons/distribution/catalog-paths.ts',
  'frontend/icons/distribution/manifest.mjs',
  'pnpm-lock.yaml',
]
const gallery = [
  ...resources,
  'frontend/icons/app',
  'frontend/icons/generated/react',
  'frontend/icons/distribution/gallery-worker.ts',
  'frontend/icons/distribution/paths.ts',
  'frontend/icons/distribution/serve.ts',
]

export function releaseInput(channel) {
  const paths = { resources, gallery }[channel]
  if (!paths) throw new Error('Unknown release channel')
  const entries = execFileSync('git', ['ls-tree', '-r', 'HEAD', '--', ...paths], { cwd: repository })
  return createHash('sha256').update(entries).digest('hex')
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  console.log(releaseInput(process.argv[2]))
}
