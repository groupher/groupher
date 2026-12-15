import { createHash } from 'node:crypto'
import { readFile } from 'node:fs/promises'
import path from 'node:path'

import { parse } from '@babel/parser'
import type { Plugin } from 'vite'

const siteEntry = /^@groupher\/icons\/site\/[A-Z][A-Za-z0-9]*$/
const geometryExport = /^export \{ default \} from ['"]\.\.\/geometry\/(glyph-[a-f0-9]{16})['"]\s*$/
const copySuffix = '?groupher-icon-consumer='
const shapeMarker = '__groupher_chunk_glyph__:'
const clonedShape = /(glyph-[a-f0-9]{16})\.tsx\?groupher-icon-consumer=[a-f0-9]{12}$/

type GlyphCall = {
  start: number | null | undefined
  end: number | null | undefined
  arguments: Array<{ type: string; value?: string; end?: number | null }>
}

function markerFrom(call: GlyphCall): string | undefined {
  const marker = call.arguments.at(-1)
  return marker?.type === 'StringLiteral' && marker.value?.startsWith(shapeMarker)
    ? marker.value
    : undefined
}

function tagFactory(source: string, shape: string): string {
  const marker = JSON.stringify(shapeMarker + shape)
  const tagged = source.replace(/,?\s*\)\s*$/, `, ${marker})\n`)
  if (tagged === source) throw new Error(`Could not tag Site glyph factory: ${shape}`)
  return tagged
}

/** Keeps generated glyph data in the client modules that render it. */
export function inlineSiteGlyphs({ localFactory = false, publishLicense = false } = {}): Plugin {
  return {
    name: 'groupher-inline-site-glyphs',
    apply: 'build',
    enforce: 'pre',
    configEnvironment(name) {
      if (name === 'client') {
        return { build: { rolldownOptions: { experimental: { nativeMagicString: true } } } }
      }
    },
    async generateBundle() {
      if (this.environment.name !== 'client' || !publishLicense) return
      this.emitFile({
        type: 'asset',
        fileName: 'icons/licenses/Site.txt',
        source: await readFile(new URL('../generated/react/site/LICENSE.txt', import.meta.url)),
      })
    },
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
      const shape = clonedShape.exec(id)?.[1]
      if (!shape) throw new Error(`Invalid Site glyph clone: ${id}`)
      const geometry = id.slice(0, index)
      const source = await readFile(geometry, 'utf8')
      if (!localFactory) return tagFactory(source, shape)
      const factory = path.resolve(path.dirname(geometry), '../../../../site/glyph.tsx')
      this.addWatchFile(factory)
      // Hosts with only a handful of glyphs avoid loading a shared SVG factory
      // from a shell that does not render those glyphs.
      const runtime = await readFile(factory, 'utf8')
      const component = source.replace(
        /^import \{ create(?:Path)?Glyph \} from ['"]\.\.\/\.\.\/\.\.\/\.\.\/site\/glyph['"]\s*/,
        '',
      )
      if (component === source) throw new Error(`Unrecognized Site glyph factory: ${geometry}`)
      return tagFactory(`${runtime}\n${component}`, shape)
    },
    renderChunk(code, chunk, _output, meta) {
      if (!code.includes(shapeMarker)) return
      const known = new Set(
        chunk.moduleIds.flatMap((id) => {
          const shape = clonedShape.exec(id)?.[1]
          return shape ? [shapeMarker + shape] : []
        }),
      )
      if (known.size === 0) return
      const editor = meta.magicString
      if (!editor)
        throw new Error('Site glyph chunk deduplication requires Rolldown native MagicString')

      const body = parse(code, { sourceType: 'module' }).program.body
      const canonical = new Map<string, string>()
      const replace = new Map<number, string>()
      for (const statement of body) {
        const node = statement.type === 'ExportNamedDeclaration' ? statement.declaration : statement
        if (node?.type !== 'VariableDeclaration') continue
        for (const binding of node.declarations) {
          if (binding.id.type !== 'Identifier' || binding.init?.type !== 'CallExpression') continue
          const marker = markerFrom(binding.init as GlyphCall)
          if (!marker || !known.has(marker) || binding.init.start == null) continue
          const prior = canonical.get(marker)
          if (prior) replace.set(binding.init.start, prior)
          else canonical.set(marker, binding.id.name)
        }
      }

      // Replacements are limited to same-shape, top-level bindings already evaluated in this
      // chunk. Other emitted call positions still have their ignored tagging arguments removed.
      const visit = (node: unknown) => {
        if (Array.isArray(node)) {
          node.forEach(visit)
          return
        }
        if (!node || typeof node !== 'object') return
        const item = node as Record<string, unknown>
        if (typeof item.type !== 'string') return
        if (item.type === 'CallExpression' && Array.isArray(item.arguments)) {
          const call = item as unknown as GlyphCall
          const marker = markerFrom(call)
          if (marker && known.has(marker)) {
            const previous = call.arguments.at(-2)
            const tail = call.arguments.at(-1)
            if (
              call.start == null ||
              call.end == null ||
              previous?.end == null ||
              tail?.end == null
            ) {
              throw new Error(`Invalid tagged Site glyph factory call in ${chunk.fileName}`)
            }
            const prior = replace.get(call.start)
            if (prior) editor.overwrite(call.start, call.end, prior)
            else editor.remove(previous.end, tail.end)
            return
          }
        }
        Object.values(item).forEach(visit)
      }
      visit(body)
      const rendered = editor.toString()
      if ([...known].some((marker) => rendered.includes(marker))) {
        throw new Error(`Unprocessed Site glyph tag in ${chunk.fileName}`)
      }
      return editor
    },
  }
}
