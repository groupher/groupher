import { describe, expect, it } from 'vitest'

import { resolveAuthRedirect } from './redirect-url'

describe('resolveAuthRedirect', () => {
  const baseUrl = 'https://auth.groupher.localhost'
  const sharedDomain = '.groupher.localhost'

  it('preserves a Workspace subdomain callback', () => {
    expect(
      resolveAuthRedirect({
        baseUrl,
        sharedDomain,
        url: 'https://ws.groupher.localhost/home',
      }),
    ).toBe('https://ws.groupher.localhost/home')
  })

  it('canonicalizes the Workspace long-name callback without losing URL state', () => {
    expect(
      resolveAuthRedirect({
        baseUrl,
        sharedDomain,
        url: 'https://workspace.groupher.localhost/home/monitoring?source=api#findings',
      }),
    ).toBe('https://ws.groupher.localhost/home/monitoring?source=api#findings')
  })

  it('rejects the retired Dash subdomain callback', () => {
    expect(
      resolveAuthRedirect({ baseUrl, sharedDomain, url: 'https://dash.groupher.localhost/home' }),
    ).toBe(baseUrl)
  })

  it('resolves a relative callback against the Auth base URL', () => {
    expect(resolveAuthRedirect({ baseUrl, sharedDomain, url: '/home' })).toBe(
      'https://auth.groupher.localhost/home',
    )
  })

  it('rejects an external lookalike domain', () => {
    expect(
      resolveAuthRedirect({
        baseUrl,
        sharedDomain,
        url: 'https://groupher.localhost.example.com/home',
      }),
    ).toBe(baseUrl)
  })

  it('rejects a callback that changes the protocol or port', () => {
    expect(
      resolveAuthRedirect({
        baseUrl,
        sharedDomain,
        url: 'http://ws.groupher.localhost/home',
      }),
    ).toBe(baseUrl)

    expect(
      resolveAuthRedirect({
        baseUrl,
        sharedDomain,
        url: 'https://ws.groupher.localhost:444/home',
      }),
    ).toBe(baseUrl)
  })
})
