import { readdirSync, readFileSync } from 'node:fs'
import path from 'node:path'
import process from 'node:process'
import { fileURLToPath } from 'node:url'
import { maskElixir } from './check-cms-context-module-boundary.mjs'

const repoRoot = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..')
const cmsRoot = path.join(repoRoot, 'backend', 'api', 'lib', 'groupher_server', 'cms')

const forbiddenLookups = new Map([
  ['articles/query.ex', ['article', 'community', 'branch_community', 'binding', 'pinned_binding']],
  ['communities/query.ex', ['get']],
  ['comments/query.ex', ['comment']],
])

const lookupOwners = new Set([
  'CMS.Articles.Query',
  'GroupherServer.CMS.Articles.Query',
  'CMS.Communities.Query',
  'GroupherServer.CMS.Communities.Query',
  'CMS.Comments.Query',
  'GroupherServer.CMS.Comments.Query',
])

/**
 * Find forbidden top-level resource lookups declared by the CMS query boundary.
 *
 * @param {string} relative Repository-relative source path.
 * @param {string} source Source text to inspect.
 * @returns {string[]} Human-readable boundary violations for the source.
 */
export const resourceLookupFindings = (relative, source) => {
  const findings = []
  const code = source.replace(/#.*/g, '')
  const base = relative.split(path.sep).slice(-2).join('/').toLowerCase()
  const declared = forbiddenLookups.get(base)

  if (declared) {
    for (const method of declared) {
      const definition = new RegExp(`^\\s*def\\s+${method}\\s*\\(`, 'm')
      if (definition.test(code)) {
        findings.push(`${relative}: forbidden resource lookup definition ${method}/…`)
      }
    }
  }

  const aliases = new Map()
  for (const [, target, explicit] of code.matchAll(/\balias\s+([A-Za-z0-9_.]+)(?:,\s*as:\s*([A-Z][A-Za-z0-9_]*))?/g)) {
    const normalized = target.replace(/^GroupherServer\./, '')
    if (lookupOwners.has(target) || lookupOwners.has(`GroupherServer.${normalized}`)) {
      aliases.set(explicit ?? target.split('.').at(-1), normalized)
    }
  }

  const methods = new Set([...forbiddenLookups.values()].flat())
  const checks = [
    ...[...lookupOwners].map((owner) => [owner, methods]),
    ...[...aliases].map(([alias, target]) => [alias, methods]),
  ]

  for (const [owner, ownerMethods] of checks) {
    for (const method of ownerMethods) {
      const call = new RegExp(`\\b${owner.replaceAll('.', '\\.')}\\s*\\.\\s*${method}\\s*\\(`)
      if (call.test(code)) {
        findings.push(`${relative}: forbidden ${owner}.${method}/… resource lookup`)
      }
    }
  }

  return findings
}

/** Detects rebuilding a public path from a binding just queried by Article ID. */
export const articlePathRoundTripFindings = (relative, source) => {
  const code = maskElixir(source)
  const articleReaders = new Set(['CMS.FrontDesk.Article', 'GroupherServer.CMS.FrontDesk.Article'])

  for (const [, alias = 'Article'] of code.matchAll(
    /^[ \t]*alias\s+(?:GroupherServer\.)?CMS\.FrontDesk\.Article(?:,\s*as:\s*([A-Z]\w*))?\s*$/gm,
  )) {
    articleReaders.add(alias)
  }

  const owners = [...articleReaders].map((owner) => owner.replaceAll('.', '\\.')).join('|')
  const definitions = [...code.matchAll(/^[ \t]*defp?\s+[a-z_]\w*[!?]?\b/gm)]
  const findings = []

  for (const [index, definition] of definitions.entries()) {
    const body = code.slice(definition.index, definitions[index + 1]?.index)
    const binding = /%(?:[A-Z]\w*\.)*ArticleBinding\s*\{[^{}]*\binner_id:\s*([a-z_]\w*)[^{}]*\}\s*<-\s*(?:GroupherServer\.)?Repo\.get_by\(\s*(?:[A-Z]\w*\.)*ArticleBinding\s*,[^()]*\barticle_id:\s*[^(),]+/g

    for (const match of body.matchAll(binding)) {
      const read = new RegExp(
        `\\b(?:${owners})\\.read\\(\\s*%\\{[^{}]*\\binner_id:\\s*${match[1]}\\b`,
      )
      if (read.test(body.slice(match.index + match[0].length))) {
        const line = code.slice(0, definition.index + match.index).split('\n').length
        findings.push(
          `${relative}:${line}: do not turn an existing Article ID into a public path just to reload the Article through FrontDesk`,
        )
      }
    }
  }

  return findings
}

const collectElixirFiles = (directory) => {
  const files = []

  for (const entry of readdirSync(directory, { withFileTypes: true })) {
    const absolute = path.join(directory, entry.name)
    if (entry.isDirectory()) files.push(...collectElixirFiles(absolute))
    else if (entry.name.endsWith('.ex')) files.push(absolute)
  }

  return files
}

const check = () => collectElixirFiles(cmsRoot).flatMap((absolute) => {
  const relative = path.relative(repoRoot, absolute)
  const source = readFileSync(absolute, 'utf8')
  const findings = []

  if (path.basename(absolute) === 'reader.ex') {
    findings.push(`${relative}: reader.ex is not allowed in CMS production code`)
  }

  source.split('\n').forEach((line, index) => {
    const code = line.replace(/#.*/, '')
    if (
      /^\s*defmodule\s+.*\.Reader\b/.test(code) ||
      /^\s*alias\s+.*\.Reader\b/.test(code) ||
      /\b(?:CMS\.)?[A-Z][A-Za-z0-9_.]*\.Reader\.[a-z_]/.test(code) ||
      /\bReader\.[a-z_]/.test(code)
    ) {
      findings.push(`${relative}:${index + 1}: ${line.trim()}`)
    }
  })

  findings.push(...resourceLookupFindings(relative, source))
  findings.push(...articlePathRoundTripFindings(relative, source))

  return findings
})

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const violations = check()

  if (violations.length > 0) {
    console.error(`CMS Query boundary violations found:\n${violations.map((item) => `- ${item}`).join('\n')}`)
    process.exit(1)
  }

  console.log('CMS Query boundary is clean.')
}
