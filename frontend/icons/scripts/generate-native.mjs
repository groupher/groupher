import { readFile, readdir } from 'node:fs/promises'

import { parseLogoSvg } from './logo-svg.mjs'

const namespace = 'http://www.w3.org/2000/svg'
const artworkCategories = ['flags', 'illustrations']
const reactAttributes = { class: 'className', 'xml:space': 'xmlSpace', 'xlink:href': 'xlinkHref' }
const fragmentPattern = /url\s*\(\s*['"]?#([\w.:-]+)['"]?\s*\)/gi

function reactName(name) {
  return (
    reactAttributes[name] ??
    (/^(?:aria|data)-/.test(name)
      ? name
      : name.replace(/-([a-z])/g, (_, char) => char.toUpperCase()))
  )
}

function idsIn(svg, prefix) {
  return new Map(
    [svg, ...svg.querySelectorAll('[id]')]
      .filter((node) => node.hasAttribute('id'))
      .map((node, index) => [node.id, `${prefix}-${index}`]),
  )
}

function rewriteAttribute(name, value, ids) {
  if (name === 'id') return ids.get(value)
  if (name === 'href' || name === 'xlink:href') return '#' + ids.get(value.slice(1))
  return value.replace(fragmentPattern, (_, id) => `url(#${ids.get(id)})`)
}

function serializeJs(value) {
  return JSON.stringify(value).replaceAll('__groupher_instance__', '" + id + "')
}

const numericSvgAttributes = new Set([
  'cx',
  'cy',
  'r',
  'rx',
  'ry',
  'x',
  'y',
  'x1',
  'x2',
  'y1',
  'y2',
  'width',
  'height',
  'fill-opacity',
  'opacity',
  'stroke-opacity',
  'stroke-width',
  'stroke-miterlimit',
])

function reactValue(name, value) {
  if (
    numericSvgAttributes.has(name) &&
    /^-?\d+(?:\.\d+)?$/.test(value) &&
    String(Number(value)) === value
  ) {
    return value
  }
  if (name !== 'style') return serializeJs(value)
  return serializeJs(
    Object.fromEntries(
      value
        .split(';')
        .filter(Boolean)
        .map((rule) => {
          const separator = rule.indexOf(':')
          return [reactName(rule.slice(0, separator)), rule.slice(separator + 1)]
        }),
    ),
  )
}

function renderElement(node, ids, root = false) {
  const attributes = [...node.attributes]
    .filter(({ name }) => !root || name !== 'xmlns')
    .map(
      ({ name, value }) =>
        `${reactName(name)}={${reactValue(name, rewriteAttribute(name, value, ids))}}`,
    )
  if (root) attributes.push('{...props}')
  const tag = [node.localName, ...attributes].join(' ')
  const children = [...node.childNodes]
    .map((child) => {
      if (child.nodeType === 1) return renderElement(child, ids)
      if (child.nodeType === 3 && child.textContent.trim())
        return `{${JSON.stringify(child.textContent)}}`
      return ''
    })
    .join('')
  return children ? `<${tag}>${children}</${node.localName}>` : `<${tag} />`
}

function reactAsset(svg, name, memo) {
  const ids = idsIn(svg, '__groupher_instance__')
  const imports = [memo && 'memo', ids.size > 0 && 'useId', 'type SVGProps'].filter(Boolean)
  return `import { ${imports.join(', ')} } from 'react'

function ${name}(props: SVGProps<SVGSVGElement>) {
  ${ids.size > 0 ? 'const id = useId()' : ''}
  return ${renderElement(svg, ids, true)}
}

export default ${memo ? `memo(${name})` : name}
`
}

function logoSymbol(svg, name) {
  const defaults = {}
  const symbol = svg.ownerDocument.createElementNS(namespace, 'symbol')
  symbol.setAttribute('id', name)
  symbol.setAttribute('viewBox', svg.getAttribute('viewBox'))
  for (const { name: attribute, value } of svg.attributes) {
    if (attribute === 'xmlns' || attribute === 'xmlns:xlink') continue
    defaults[reactName(attribute)] = value
    if (attribute === 'preserveAspectRatio') symbol.setAttribute(attribute, value)
  }
  const ids = idsIn(svg, name)
  for (const node of svg.querySelectorAll('*')) {
    for (const attribute of node.attributes) {
      attribute.value = rewriteAttribute(attribute.name, attribute.value, ids)
    }
  }
  symbol.append(...svg.childNodes)
  return { defaults, symbol: symbol.outerHTML.replace(' xmlns="' + namespace + '"', '') }
}

async function catalogAssets(kind, categories = []) {
  const root = new URL(`../${kind}/`, import.meta.url)
  const { entries } = JSON.parse(await readFile(new URL('catalog.json', root), 'utf8'))
  const files = new Set(
    (
      await Promise.all(
        (categories.length ? categories : ['']).map(async (category) =>
          (await readdir(category ? new URL(category + '/', root) : root))
            .filter((file) => file.endsWith('.svg'))
            .map((file) => (category ? `${category}/${file}` : file)),
        ),
      )
    ).flat(),
  )
  const names = new Set()
  const results = []
  for (const entry of entries) {
    const { name, category, path, source, license, licenseFile, inherited, inline } = entry
    if (
      !/^[A-Z][A-Za-z0-9]*$/.test(name) ||
      names.has(name) ||
      (categories.length > 0 && !categories.includes(category))
    ) {
      throw new Error(`Invalid or duplicate ${kind} entry: ${name}`)
    }
    const validPath =
      kind === 'logos'
        ? typeof path === 'string' &&
          path.startsWith(category + '/') &&
          /^[a-z0-9]+(?:-[a-z0-9]+)*\.svg$/.test(path.slice(category.length + 1))
        : kind === 'landing'
          ? typeof path === 'string' && /^[a-z0-9]+(?:-[a-z0-9]+)*\.svg$/.test(path)
          : path === `${category}/${name}.svg`
    if (!validPath || !files.delete(path) || !source) {
      throw new Error(`Invalid or missing ${kind} SVG: ${path}`)
    }
    if (
      kind === 'logos' &&
      ((!inherited && (!license || !licenseFile)) ||
        (inline != null && typeof inline !== 'boolean'))
    ) {
      throw new Error(`Invalid logo license or inline flag: ${name}`)
    }
    if (licenseFile && !/^[a-z]+\/[\w.]+\.txt$/.test(licenseFile)) {
      throw new Error(`Invalid ${kind} license notice: ${licenseFile}`)
    }
    names.add(name)
    const svg = parseLogoSvg(await readFile(new URL(path, root), 'utf8'), path).root
    const notice = licenseFile && (await readFile(new URL(licenseFile, root), 'utf8'))
    results.push({ entry, svg, notice })
  }
  if (files.size > 0) throw new Error(`Unregistered ${kind} sources: ${[...files].join(', ')}`)
  return results
}

export async function buildNativeAssets(logoCategories) {
  const files = new Map()
  const symbols = []
  const notices = new Map()
  const logoNames = []
  for (const { entry, svg, notice } of await catalogAssets('logos', logoCategories)) {
    const { name, inline, memo, licenseFile } = entry
    logoNames.push(name)
    files.set(`svg/logos/${name}.svg`, svg.outerHTML + '\n')
    if (inline) {
      files.set(`react/logos/entries/${name}.tsx`, reactAsset(svg, name, memo))
      continue
    }
    const logo = logoSymbol(svg, name)
    symbols.push(logo.symbol)
    if (notice) notices.set(licenseFile, notice)
    files.set(
      `react/logos/entries/${name}.tsx`,
      `import { spriteLogo } from '../../../../logos/SpriteLogo'

export default spriteLogo(${JSON.stringify(name)}, ${JSON.stringify(logo.defaults)})
`,
    )
  }
  const metadata = [...notices]
    .sort(([a], [b]) => a.localeCompare(b, 'en'))
    .map(
      ([, notice]) =>
        '<metadata>' +
        notice.replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;') +
        '</metadata>',
    )
  files.set(
    'svg/logos.sprite.svg',
    ['<svg xmlns="http://www.w3.org/2000/svg">', ...metadata, ...symbols, '</svg>', ''].join('\n'),
  )
  files.set(
    'react/logos/index.ts',
    logoNames
      .sort()
      .map((name) => `export { default as ${name} } from './entries/${name}'\n`)
      .join(''),
  )
  files.set(
    'types/logos.ts',
    `export type TLogoName = ${logoNames.map(JSON.stringify).join(' | ')}\n`,
  )
  for (const { entry, svg } of await catalogAssets('artwork', artworkCategories)) {
    if (entry.export !== entry.name && entry.export !== `nation/${entry.name}`) {
      throw new Error(`Invalid artwork subpath: ${entry.export}`)
    }
    files.set(`react/artwork/${entry.export}.tsx`, reactAsset(svg, entry.name, entry.memo))
    files.set(`svg/artwork/${entry.name}.svg`, svg.outerHTML + '\n')
  }
  for (const { entry, svg } of await catalogAssets('landing')) {
    if (entry.export !== entry.name) {
      throw new Error(`Invalid landing subpath: ${entry.export}`)
    }
    files.set(`react/landing/${entry.name}.tsx`, reactAsset(svg, entry.name, entry.memo))
    files.set(`svg/landing/${entry.name}.svg`, svg.outerHTML + '\n')
  }
  return files
}
