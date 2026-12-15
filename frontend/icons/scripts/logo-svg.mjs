import { parse } from '@babel/parser'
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

export function inspectLogoSvg(svg, file) {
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
  return { viewBox: root.getAttribute('viewBox'), needsInstanceIds: ids.size > 0 }
}

export function checkLogoComponent(source, file, { inherited = false } = {}) {
  const ast = parse(source, { sourceType: 'module', plugins: ['jsx', 'typescript'] })
  function visit(node) {
    if (node.type === 'JSXOpeningElement') {
      const tag = node.name.name
      if (
        prohibited.has(tag) &&
        !(inherited && tag === 'style' && node.selfClosing && !node.attributes.length)
      ) {
        throw new Error(`${file}: active SVG element ${tag}`)
      }
    }
    if (node.type === 'JSXAttribute') {
      const name =
        node.name.type === 'JSXNamespacedName'
          ? `${node.name.namespace.name}:${node.name.name.name}`
          : node.name.name
      if (typeof name === 'string') {
        const value =
          node.value?.value ??
          (node.value?.expression?.type === 'TemplateLiteral'
            ? node.value.expression.quasis.map(({ value }) => value.cooked).join('id')
            : (node.value?.expression?.value ?? ''))
        verifyAttribute(name, String(value), file)
      }
    }
    if (node.type === 'StringLiteral') verifyText('value', node.value, file)
    for (const value of Object.values(node)) {
      if (Array.isArray(value)) {
        for (const item of value) if (item?.type) visit(item)
      } else if (value?.type) {
        visit(value)
      }
    }
  }
  visit(ast)
}
