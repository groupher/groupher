import { QueryClient } from '@tanstack/react-query'
import { beforeEach, describe, expect, it, vi } from 'vitest'

import type { TDsb } from '~/spec'

import { dsbKeys, dsbQueries } from './dsb'

const mocks = vi.hoisted(() => ({
  fetchCommunity: vi.fn(),
  parseDashboard: vi.fn(),
}))

vi.mock('./communitySource', () => ({ fetchCommunity: mocks.fetchCommunity }))
vi.mock('~/lib/ssr/parse', () => ({ parseDashboard: mocks.parseDashboard }))

const dsb = (title: string): TDsb => ({ title }) as unknown as TDsb

describe('dsbQueries.slug', () => {
  beforeEach(() => {
    vi.clearAllMocks()
    mocks.parseDashboard.mockImplementation((raw: string) => dsb(raw))
  })

  it('discards a stale fetch response that resolves after a newer one', async () => {
    const client = new QueryClient()
    const { queryFn } = dsbQueries.slug('home')

    let resolveFirst!: (value: string) => void
    let resolveSecond!: (value: string) => void
    mocks.fetchCommunity
      .mockImplementationOnce(
        () =>
          new Promise<string>((resolve) => {
            resolveFirst = resolve
          }),
      )
      .mockImplementationOnce(
        () =>
          new Promise<string>((resolve) => {
            resolveSecond = resolve
          }),
      )

    const context = { queryKey: dsbKeys.slug('home'), client } as never
    const first = queryFn!(context)
    const second = queryFn!(context)

    // The newer request (second) resolves first and lands in cache.
    resolveSecond('B')
    const secondResult = await second
    client.setQueryData(dsbKeys.slug('home'), secondResult)

    // The older request (first) resolves later; its value must be discarded.
    resolveFirst('A')
    const firstResult = await first

    expect(firstResult).toEqual(dsb('B'))
    expect(client.getQueryData(dsbKeys.slug('home'))).toEqual(dsb('B'))
  })
})
