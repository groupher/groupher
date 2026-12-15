import { mkdir, readFile, readdir, rm, writeFile } from 'node:fs/promises'
import { join } from 'node:path'

import { format } from 'oxfmt'

import { renderLogoSymbol } from './logo-sprite.mjs'
import { checkLogoComponent } from './logo-svg.mjs'

const root = new URL('../logos/', import.meta.url)
const { logoCategories } = JSON.parse(
  await readFile(new URL('../site/catalog.json', import.meta.url), 'utf8'),
)
const { entries } = JSON.parse(await readFile(new URL('catalog.json', root), 'utf8'))
const options = JSON.parse(
  await readFile(new URL('../../core/config/oxfmt.json', import.meta.url), 'utf8'),
)
const check = process.argv.includes('--check')
const assets = new Set(
  (
    await Promise.all(
      logoCategories.map(async (category) =>
        (await readdir(new URL(`${category}/`, root)))
          .filter((file) => file.endsWith('.tsx'))
          .map((file) => join(category, file)),
      ),
    )
  ).flat(),
)
const generated = new Map()
const names = new Set()
const symbols = []
const licenseTexts = new Map()
const spriteLicenses = new Set()
for (const {
  name,
  path,
  category,
  source,
  license,
  licenseFile,
  inherited,
  inline = false,
} of entries) {
  if (!/^[A-Z][\w]*$/.test(name) || names.has(name) || !logoCategories.includes(category)) {
    throw new Error(`Invalid or duplicate logo entry: ${name}`)
  }
  if (path !== `${category}/${name}.tsx` || !assets.delete(path) || !source) {
    throw new Error(`Invalid or missing logo source: ${path}`)
  }
  if ((!license || !licenseFile) && !inherited) {
    throw new Error(`New logo requires a documented license: ${name}`)
  }
  if (typeof inline !== 'boolean') throw new Error(`Invalid inline flag for ${name}`)
  if (licenseFile && !licenseTexts.has(licenseFile)) {
    licenseTexts.set(licenseFile, await readFile(new URL(licenseFile, root), 'utf8'))
  }
  const sourceCode = await readFile(new URL(path, root), 'utf8')
  checkLogoComponent(sourceCode, path, { inherited })
  names.add(name)
  if (inline) {
    generated.set(`entries/${name}.ts`, `export { default } from '../${path.slice(0, -4)}'\n`)
    continue
  }
  const { defaults, symbol } = await renderLogoSymbol(name, sourceCode, path)
  symbols.push(symbol)
  if (licenseFile) spriteLicenses.add(licenseFile)
  generated.set(
    `entries/${name}.ts`,
    `import { spriteLogo } from '../SpriteLogo'\n\nexport default spriteLogo(${JSON.stringify(name)}, ${JSON.stringify(defaults)})\n`,
  )
}
if (assets.size) throw new Error(`Unregistered logos: ${[...assets].join(', ')}`)
generated.set(
  'index.ts',
  [...names]
    .sort()
    .map((name) => `export { default as ${name} } from './entries/${name}'\n`)
    .join(''),
)
generated.set(
  'types.ts',
  `export type TLogoName = ${[...names].sort().map(JSON.stringify).join(' | ')}\n`,
)
const entriesDir = new URL('entries/', root)
if (!check) await mkdir(entriesDir, { recursive: true })
for (const existing of await readdir(entriesDir)) {
  const relative = `entries/${existing}`
  if (generated.has(relative)) continue
  if (check) throw new Error(`Unexpected generated logo entry: ${relative}`)
  await rm(new URL(relative, root))
}
for (const [path, code] of generated) {
  const { code: output, errors } = await format(path, code, options)
  if (errors.length) throw new Error(`Failed to format logo exports: ${path}`)
  const url = new URL(path, root)
  if (!check) await writeFile(url, output)
  else if ((await readFile(url, 'utf8')) !== output)
    throw new Error(`Generated logo exports are stale: ${path}`)
}

const notices = [...spriteLicenses].sort().map((licenseFile) => {
  const text = licenseTexts
    .get(licenseFile)
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
  return `<metadata>${text}</metadata>`
})
const sprite = [
  '<svg xmlns="http://www.w3.org/2000/svg">',
  ...notices,
  ...symbols,
  '</svg>',
  '',
].join('\n')
const spriteFile = new URL('logos.sprite.svg', root)
if (!check) await writeFile(spriteFile, sprite)
else if ((await readFile(spriteFile, 'utf8')) !== sprite)
  throw new Error('Generated logo sprite is stale')
