import { createHash } from 'node:crypto'
import { readFile } from 'node:fs/promises'
import path from 'node:path'

import type { Plugin } from 'vite'

const siteEntry = /^@groupher\/icons\/site\/[A-Z][A-Za-z0-9]*$/
const geometryExport = /^export \{ default \} from ['"]\.\.\/geometry\/(glyph-[a-f0-9]{16})['"]\s*$/
const copySuffix = '?groupher-icon-consumer='

/** Keeps generated glyph data in the client modules that render it. */
export function inlineSiteGlyphs({ localFactory = false } = {}): Plugin {
  return {
    name: 'groupher-inline-site-glyphs',
    apply: 'build',
    enforce: 'pre',
    async resolveId(source, importer) {
      if (this.environment.name !== 'client' || !importer || !siteEntry.test(source)) return
      const resolved = await this.resolve(source, importer, { skipSelf: true })
      if (!resolved || resolved.external) return
      const exported = geometryExport.exec(await readFile(resolved.id, 'utf8'))
      if (!exported) throw new Error(`Invalid Site geometry export: ${source}`)
      const geometry = path.resolve(path.dirname(resolved.id), '../geometry', exported[1] + '.tsx')
      const relativeImporter = path.relative(
        path.resolve(import.meta.dirname, '../../..'),
        importer,
      )
      const identity = createHash('sha256').update(relativeImporter).digest('hex').slice(0, 12)
      return { id: geometry + copySuffix + identity, moduleSideEffects: false }
    },
    async load(id) {
      const index = id.indexOf(copySuffix)
      if (index === -1) return
      const geometry = id.slice(0, index)
      const source = await readFile(geometry, 'utf8')
      if (!localFactory) return source
      const factory = path.resolve(path.dirname(geometry), '../../glyph.tsx')
      this.addWatchFile(factory)
      // Hosts with only a handful of glyphs avoid loading a shared SVG factory
      // from a shell that does not render those glyphs.
      const runtime = await readFile(factory, 'utf8')
      const component = source.replace(
        /^import \{ create(?:Path)?Glyph \} from ['"]\.\.\/\.\.\/glyph['"]\s*/,
        '',
      )
      if (component === source) throw new Error(`Unrecognized Site glyph factory: ${geometry}`)
      return `${runtime}\n${component}`
    },
  }
}
