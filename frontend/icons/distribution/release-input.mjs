import { execFileSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import { fileURLToPath, pathToFileURL } from 'node:url'

const repository = fileURLToPath(new URL('../../../', import.meta.url))
const shared = [
  'frontend/icons/site',
  'frontend/icons/logos',
  'frontend/icons/artwork',
  'frontend/icons/providers',
  'frontend/icons/iconhub',
  'frontend/icons/package.json',
  'frontend/icons/scripts/generate-iconhub.mjs',
  'frontend/icons/scripts/logo-svg.mjs',
  'frontend/icons/distribution/catalog-paths.ts',
  'pnpm-lock.yaml',
]
const resources = [
  ...shared,
  'frontend/icons/generated/svg',
  'frontend/icons/generated/react/site/LICENSE.txt',
  'frontend/icons/distribution/build.mjs',
  'frontend/icons/distribution/manifest.mjs',
]
const gallery = [
  ...shared,
  'frontend/icons/generated/svg/logos.sprite.svg',
  'frontend/icons/app',
  'frontend/icons/generated/react',
  'frontend/icons/oxfmt.json',
  'frontend/icons/scripts/bundle-provenance.mjs',
  'frontend/icons/scripts/check-import.mjs',
  'frontend/icons/scripts/generate-native.mjs',
  'frontend/icons/scripts/generate-site.mjs',
  'frontend/icons/scripts/logo-assets.ts',
  'frontend/icons/scripts/react-icons.mjs',
  'frontend/icons/scripts/scan-usage.mjs',
  'frontend/icons/scripts/snapshot.mjs',
  'frontend/icons/scripts/usage-assets.mjs',
  'frontend/icons/scripts/usage-ast.mjs',
  'frontend/icons/scripts/usage-resolve.mjs',
  'frontend/icons/scripts/usage-styles.mjs',
  'frontend/icons/distribution/gallery-worker.ts',
  'frontend/icons/distribution/paths.ts',
  'frontend/icons/distribution/serve.ts',
  'frontend/icons/distribution/release-assets.ts',
]

export function releaseInput(channel) {
  const paths = { resources, gallery }[channel]
  if (!paths) throw new Error('Unknown release channel')
  const entries = execFileSync('git', ['ls-tree', '-r', 'HEAD', '--', ...paths], {
    cwd: repository,
    encoding: 'utf8',
  })
  const inputs =
    channel === 'gallery'
      ? entries.replace(/^.*\tfrontend\/icons\/providers\/previews\/.*\n/gm, '')
      : entries
  return createHash('sha256').update(inputs).digest('hex')
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  console.log(releaseInput(process.argv[2]))
}
