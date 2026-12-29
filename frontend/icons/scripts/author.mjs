import { readFile } from 'node:fs/promises'
import { resolve } from 'node:path'
import { pathToFileURL } from 'node:url'

import { buildSite, readInputs } from './generate-site.mjs'
import { inspectLogoSvg } from './logo-svg.mjs'
import { runWrite } from './transaction.mjs'

const normalize = (value) =>
  value
    .normalize('NFKC')
    .toLowerCase()
    .replace(/[^\p{L}\p{N}]/gu, '')

export function findSite(catalog, query) {
  const search = normalize(query)
  if (!search) throw new Error('Provide a name, keyword, or source file')
  return catalog.entries.filter(({ name, description, keywords }) =>
    [
      name,
      description,
      ...keywords,
      ...Object.values(catalog.providers).map((map) => map[name]),
    ].some((value) => value && normalize(value).includes(search)),
  )
}

export async function applySite(proposal, options) {
  return runWrite(async ({ inputs, publish }) => {
    const { catalog, config, version } = inputs
    if (proposal.expectedVersion !== version) {
      throw new Error(`Icons inputs changed; plan again against ${version}`)
    }

    const proposals = proposal.entries ?? [proposal]
    if (!Array.isArray(proposals) || !proposals.length) throw new Error('Proposal requires entries')
    const next = structuredClone(catalog)
    const names = new Set()
    for (const { entry, mappings } of proposals) {
      if (!entry?.name || !Array.isArray(entry.keywords) || !mappings || names.has(entry.name)) {
        throw new Error('Proposal requires unique classified entries and source mappings')
      }
      names.add(entry.name)
      const existing = next.entries.find(({ name }) => name === entry.name)
      if (existing) {
        const fields = ['category', 'description', 'pair', 'filled']
        if (fields.some((field) => existing[field] !== entry[field])) {
          throw new Error(`Existing semantic conflicts with proposal: ${entry.name}`)
        }
        existing.keywords = [...new Set([...existing.keywords, ...entry.keywords])]
      } else {
        next.entries.push({ ...entry })
      }

      for (const [provider, source] of Object.entries(mappings)) {
        if (!Object.hasOwn(next.providers, provider))
          throw new Error(`Unknown provider: ${provider}`)
        const current = next.providers[provider][entry.name]
        if (current && current !== source) {
          throw new Error(`Existing source conflicts with proposal: ${provider}/${entry.name}`)
        }
        next.providers[provider][entry.name] = source
      }
    }
    for (const entry of next.entries.filter(({ name, pair }) => names.has(name) && pair)) {
      const pair = next.entries.find(({ name }) => name === entry.pair)
      if (!pair || (pair.pair && pair.pair !== entry.name)) {
        throw new Error(`State ${entry.pair} is missing or already paired`)
      }
      pair.pair = entry.name
    }

    const [name] = names
    if (JSON.stringify(next) === JSON.stringify(catalog)) {
      return { status: 'reuse', name, version }
    }
    const { generated, coverage, missing } = await buildSite(next, config.provider)
    if (missing.length) {
      throw new Error(
        `Missing ${config.provider} assets: ${missing.map(({ name, path }) => path ?? name).join(', ')}`,
      )
    }
    for (const { entry, mappings } of proposals) {
      for (const provider of Object.keys(mappings)) {
        const row = coverage[provider].entries.find(({ name }) => name === entry.name)
        if (row.status !== 'covered')
          throw new Error(`Missing ${provider} asset: ${row.path ?? row.name}`)
      }
    }
    await publish({ generated, catalog: next, version })
    return {
      status: catalog.entries.some((entry) => entry.name === name) ? 'updated' : 'added',
      name,
      version: (await readInputs(options?.directory)).version,
    }
  }, options)
}

async function main() {
  const [command, value] = process.argv.slice(2)
  if (command === 'find' && value) {
    const { catalog, version } = await readInputs()
    console.log(
      JSON.stringify({ expectedVersion: version, candidates: findSite(catalog, value) }, null, 2),
    )
    return
  }
  if (command === 'apply' && value) {
    const proposal = JSON.parse(await readFile(resolve(value), 'utf8'))
    console.log(JSON.stringify(await applySite(proposal), null, 2))
    return
  }
  if (command === 'inspect-logo' && value) {
    console.log(
      JSON.stringify(inspectLogoSvg(await readFile(resolve(value), 'utf8'), value), null, 2),
    )
    return
  }
  throw new Error(
    'Usage: author.mjs find <name, keyword, or source> | apply <proposal.json> | inspect-logo <candidate.svg>',
  )
}

if (process.argv[1] && pathToFileURL(resolve(process.argv[1])).href === import.meta.url) {
  main().catch((error) => {
    console.error(error.message)
    process.exitCode = 1
  })
}
