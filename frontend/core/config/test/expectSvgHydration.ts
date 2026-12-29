import { act, type ReactNode } from 'react'
import { hydrateRoot } from 'react-dom/client'
import { renderToString } from 'react-dom/server'
import { expect, vi } from 'vitest'

const localUrls = (value: string) =>
  Array.from(value.matchAll(/url\(\s*['"]?#([^'"\s)]+)['"]?\s*\)/g), ([, id]) => id)

function expectLocalReferences(container: HTMLElement) {
  const globalIds = new Set<string>()
  const references: string[][] = []

  for (const svg of container.querySelectorAll('svg')) {
    const elements = [svg, ...svg.querySelectorAll<SVGElement>('*')]
    const localIds = new Set<string>()
    for (const { id } of elements) {
      if (!id) continue
      expect(globalIds.has(id), `Duplicate SVG definition ${id}`).toBe(false)
      globalIds.add(id)
      localIds.add(id)
    }

    const refs: string[] = []
    for (const element of elements) {
      if (element.localName === 'style') refs.push(...localUrls(element.textContent ?? ''))
      for (const attr of element.attributes) {
        refs.push(...localUrls(attr.value))
        if (attr.localName === 'href' && attr.value.startsWith('#')) refs.push(attr.value.slice(1))
      }
    }
    for (const ref of refs) {
      expect(localIds.has(ref), `Missing SVG definition in the same instance ${ref}`).toBe(true)
    }
    references.push(refs)
  }

  return references
}

/** Verifies that repeated SVG instances retain local definitions during SSR and hydration. */
export async function expectSvgHydration(tree: ReactNode, svgCount: number, minRefs = 1) {
  const identifierPrefix = 'svg-regression-'
  const container = document.createElement('div')
  const onRecoverableError = vi.fn()
  const consoleError = vi.spyOn(console, 'error')
  container.innerHTML = renderToString(tree, { identifierPrefix })
  document.body.append(container)
  let root: ReturnType<typeof hydrateRoot> | undefined
  const serverSvgs = [...container.querySelectorAll('svg')]
  try {
    const serverMarkup = container.innerHTML
    expect(serverSvgs).toHaveLength(svgCount)
    const serverReferences = expectLocalReferences(container)
    expect(serverReferences.flat().length).toBeGreaterThanOrEqual(minRefs)
    await act(() => {
      root = hydrateRoot(container, tree, { identifierPrefix, onRecoverableError })
    })
    expect(onRecoverableError).not.toHaveBeenCalled()
    expect(consoleError).not.toHaveBeenCalled()
    expect(container.innerHTML).toBe(serverMarkup)
    const hydratedSvgs = [...container.querySelectorAll('svg')]
    for (const [index, svg] of serverSvgs.entries()) expect(hydratedSvgs[index]).toBe(svg)
    expect(expectLocalReferences(container)).toEqual(serverReferences)
  } finally {
    await act(() => root?.unmount())
    container.remove()
    consoleError.mockRestore()
  }
  return serverSvgs
}
