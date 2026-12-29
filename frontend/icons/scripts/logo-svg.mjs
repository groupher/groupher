import { JSDOM } from 'jsdom'

const parser = new new JSDOM().window.DOMParser()
const namespace = 'http://www.w3.org/2000/svg'
const prohibited = new Set([
  'a',
  'animate',
  'animateMotion',
  'animateTransform',
  'discard',
  'foreignObject',
  'iframe',
  'image',
  'script',
  'set',
  'style',
])
const localReference = /^#[A-Za-z0-9_.:-]+$/
const unsafeUrl = /(?:javascript\s*:|@import|expression\s*\(|\\)/i

function verifyText(name, value, file) {
  if (unsafeUrl.test(value)) throw new Error(`${file}: unsafe ${name}`)
  const locations = [...value.matchAll(/url\s*\(/gi)]
  const references = [...value.matchAll(/url\s*\(\s*(?:'([^']*)'|"([^"]*)"|([^)]*))\)/gi)]
  if (locations.length !== references.length)
    throw new Error(`${file}: malformed SVG URL in ${name}`)
  for (const [, single, double, plain] of references) {
    if (!localReference.test((single ?? double ?? plain).trim())) {
      throw new Error(`${file}: external URL in ${name}`)
    }
  }
}

function verifyAttribute(name, value, file) {
  if (
    /^on[a-z]/i.test(name) ||
    name === 'dangerouslySetInnerHTML' ||
    name === 'xml:base' ||
    /(?:^|:)src$/i.test(name)
  ) {
    throw new Error(`${file}: active SVG attribute ${name}`)
  }
  if (/^(?:href|xlinkHref|xlink:href)$/.test(name)) {
    if (!localReference.test(value)) throw new Error(`${file}: external SVG reference in ${name}`)
  }
  verifyText(name, value, file)
}

export function parseLogoSvg(svg, file) {
  if (/<!DOCTYPE|<!ENTITY|<\?/i.test(svg)) throw new Error(`${file}: unsafe SVG directive`)
  const root = parser.parseFromString(svg, 'image/svg+xml').documentElement
  if (
    root.localName !== 'svg' ||
    root.namespaceURI !== namespace ||
    !root.getAttribute('viewBox')
  ) {
    throw new Error(`${file}: valid SVG root and viewBox required`)
  }
  const ids = new Set()
  const refs = []
  for (const node of [root, ...root.querySelectorAll('*')]) {
    if (node.namespaceURI !== namespace || prohibited.has(node.localName)) {
      throw new Error(`${file}: active SVG element ${node.localName}`)
    }
    for (const { name, value } of node.attributes) {
      verifyAttribute(name, value, file)
      if (name === 'id') {
        if (ids.has(value)) throw new Error(`${file}: duplicate SVG id ${value}`)
        ids.add(value)
      } else if (/^(?:href|xlink:href)$/.test(name)) {
        refs.push(value.slice(1))
      }
      for (const match of value.matchAll(/url\s*\(\s*['"]?#([\w.:-]+)['"]?\s*\)/gi))
        refs.push(match[1])
    }
  }
  for (const ref of refs) {
    if (!ids.has(ref)) throw new Error(`${file}: undefined SVG fragment ${ref}`)
  }
  return { root, viewBox: root.getAttribute('viewBox'), needsInstanceIds: ids.size > 0 }
}

export function inspectLogoSvg(svg, file) {
  const { viewBox, needsInstanceIds } = parseLogoSvg(svg, file)
  return { viewBox, needsInstanceIds }
}
