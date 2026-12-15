import { JSDOM } from 'jsdom'
import { createElement } from 'react'
import { renderToStaticMarkup } from 'react-dom/server'
import { transformWithOxc } from 'vite'

import { inspectLogoSvg } from './logo-svg.mjs'

const { DOMParser, XMLSerializer } = new JSDOM().window
const parser = new DOMParser()
const serializer = new XMLSerializer()
const namespace = 'http://www.w3.org/2000/svg'
const reactAttributes = {
  class: 'className',
  'xml:space': 'xmlSpace',
  'fill-rule': 'fillRule',
  'clip-rule': 'clipRule',
}

export async function renderLogoSymbol(name, source, file) {
  const { code } = await transformWithOxc(source, file, { jsx: { runtime: 'automatic' } })
  const compiled = code.replace(
    /from "(react(?:\/jsx-runtime)?)"/g,
    (_, module) => 'from ' + JSON.stringify(import.meta.resolve(module)),
  )
  const { default: Logo } = await import(
    'data:text/javascript;base64,' + Buffer.from(compiled).toString('base64')
  )
  const markup = renderToStaticMarkup(createElement(Logo, { xmlns: namespace }), {
    identifierPrefix: name + '-',
  })
  const document = parser.parseFromString(markup, 'image/svg+xml')
  const svg = document.documentElement
  for (const emptyStyle of svg.querySelectorAll('style:empty')) emptyStyle.remove()
  const { viewBox } = inspectLogoSvg(serializer.serializeToString(svg), file)

  const ids = new Map(
    [...svg.querySelectorAll('[id]')].map((node, index) => [node.id, `${name}-${index}`]),
  )
  for (const node of svg.querySelectorAll('*')) {
    for (const { name: attribute, value } of [...node.attributes]) {
      if (attribute === 'id') {
        node.setAttribute(attribute, ids.get(value))
      } else if (attribute === 'href' || attribute === 'xlink:href') {
        node.setAttribute(attribute, '#' + ids.get(value.slice(1)))
      } else if (value.includes('url(')) {
        node.setAttribute(
          attribute,
          value.replace(
            /url\s*\(\s*['"]?#([\w.:-]+)['"]?\s*\)/gi,
            (_match, id) => `url(#${ids.get(id)})`,
          ),
        )
      }
    }
  }

  const symbol = document.createElementNS(namespace, 'symbol')
  symbol.setAttribute('id', name)
  symbol.setAttribute('viewBox', viewBox)
  const defaults = {}
  for (const { name: attribute, value } of svg.attributes) {
    if (attribute === 'xmlns' || attribute === 'xmlns:xlink') continue
    defaults[reactAttributes[attribute] ?? attribute] = value
    if (attribute === 'preserveAspectRatio') symbol.setAttribute(attribute, value)
  }
  symbol.append(...svg.childNodes)
  return {
    defaults,
    symbol: serializer.serializeToString(symbol).replace(' xmlns="' + namespace + '"', ''),
  }
}
