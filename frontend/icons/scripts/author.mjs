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

    const { entry, mappings } = proposal
    if (!entry?.name || !mappings || Object.keys(mappings).length === 0) {
      throw new Error('Proposal requires a classified entry and source mappings')
    }
    if (catalog.entries.some(({ name }) => name === entry.name)) {
      return { status: 'reuse', name: entry.name, version }
    }

    const next = structuredClone(catalog)
    next.entries.push(entry)
    if (entry.pair) {
      const pair = next.entries.find(({ name }) => name === entry.pair)
      if (!pair || pair.pair) throw new Error(`State ${entry.pair} is missing or already paired`)
      pair.pair = entry.name
    }
    for (const [provider, name] of Object.entries(mappings)) {
      if (!Object.hasOwn(next.providers, provider)) throw new Error(`Unknown provider: ${provider}`)
      next.providers[provider][entry.name] = name
    }

    const { generated, missing } = await buildSite(next, config.provider)
    if (missing.length) {
      throw new Error(
        `Missing ${config.provider} assets: ${missing.map(({ name, path }) => path ?? name).join(', ')}`,
      )
    }
    await publish({ generated, catalog: next, version })
    return {
      status: 'added',
      name: entry.name,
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
