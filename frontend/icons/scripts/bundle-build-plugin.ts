import { createHash } from 'node:crypto'
import { mkdirSync, writeFileSync } from 'node:fs'
import path from 'node:path'

import type { Plugin } from 'vite'

/**
 * Records Vite's final module provenance alongside diagnostic builds.
 * The observer never changes rendered code or emits a deployable asset.
 */
export function observeIconBundle(host: string): Plugin | undefined {
  const diagnostics = process.env.ICONS_BUNDLE_BUILD_DIR
  const zeroReference = process.env.ICONS_BUNDLE_ZERO_REFERENCE === '1'
  if (!diagnostics) return undefined

  const repoRoot = path.resolve(import.meta.dirname, '../../..')
  if (!path.isAbsolute(diagnostics)) {
    throw new Error('ICONS_BUNDLE_BUILD_DIR must be an absolute, private diagnostics directory')
  }

  const normalize = (id: string) =>
    id.split(`${repoRoot}${path.sep}`).join('').replaceAll('\\', '/')
  const sha256 = (code: string | Uint8Array) => createHash('sha256').update(code).digest('hex')
  return {
    name: 'groupher-icon-bundle-observer',
    apply: 'build',
    enforce: 'pre',
    async transform(code, id) {
      if (
        !zeroReference ||
        !/\.[cm]?[jt]sx?(?:[?].*)?$/.test(id) ||
        !code.includes('@groupher/icons/site')
      )
        return
      const { withoutSystemIcons } = await import('./bundle-zero-reference.ts')
      const transformed = withoutSystemIcons(code, id)
      if (transformed !== null) return { code: transformed, map: null }
    },
    writeBundle(options, bundle) {
      const environment = this.environment.name
      const providerProvenance: Record<string, string[]> = {}
      const provider =
        /(?:^|\/)node_modules\/(?:@phosphor-icons|@fortawesome|@heroicons|lucide-react)(?:[\/]|$)/
      for (const id of this.getModuleIds()) {
        if (!provider.test(id)) continue
        const visited = new Set<string>()
        const inbound = new Set<string>()
        const pending = [id]
        for (const current of pending) {
          if (visited.has(current)) continue
          visited.add(current)
          const info = this.getModuleInfo(current)
          if (!info) continue
          for (const importer of [...info.importers, ...info.dynamicImporters]) {
            if (provider.test(importer)) pending.push(importer)
            else inbound.add(normalize(importer))
          }
        }
        providerProvenance[normalize(id)] = [...inbound].sort()
      }
      const files = Object.values(bundle)
        .map((item) => {
          if (item.type === 'asset') {
            return { file: item.fileName, type: 'asset', sha256: sha256(item.source) }
          }
          return {
            file: item.fileName,
            type: 'chunk',
            sha256: sha256(item.code),
            entry: item.isEntry,
            dynamicEntry: item.isDynamicEntry,
            facade: item.facadeModuleId && normalize(item.facadeModuleId),
            imports: item.imports,
            dynamicImports: item.dynamicImports,
            exports: item.exports,
            modules: Object.entries(item.modules)
              .map(([id, module]) => ({
                id: normalize(id),
                bytes: module.renderedLength,
                exports: module.renderedExports,
              }))
              .sort((left, right) => left.id.localeCompare(right.id)),
          }
        })
        .sort((left, right) => left.file.localeCompare(right.file))

      mkdirSync(diagnostics, { recursive: true })
      const index = {
        host,
        environment,
        zeroReference,
        output: normalize(options.dir ?? path.dirname(options.file ?? '.')),
        files,
        providerProvenance,
      }
      writeFileSync(
        path.join(diagnostics, `${host}-${environment}.json`),
        `${JSON.stringify(index, null, 2)}\n`,
        { flag: 'wx' },
      )
    },
  }
}
