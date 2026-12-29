import { describe, expect, it } from 'vitest'

import { canonicalWorkspaceResponse } from './workspace-host'

describe('Workspace canonical host', () => {
  it('recognizes every community page when a slug overlaps a resource directory', () => {
    const files = Object.keys(import.meta.glob('../routes/$community/**/*.tsx'))
    expect(files.length).toBeGreaterThan(0)
    for (const file of files) {
      if (/\/(?:-|route\.tsx)/.test(file)) continue
      const path = file
        .replace('../routes/$community/', '')
        .replace(/(?:index)?\.tsx$/, '')
        .replace('$id', '12')
      const response = canonicalWorkspaceResponse(
        new Request(`https://workspace.groupher.com/icons/${path}`, {
          headers: { accept: 'text/html' },
        }),
      )
      expect(response?.status, file).toBe(308)
    }
  })

  it.each(['icons', 'avatars', 'wallpaper', 'locales', 'pattern', 'pwa', 'landing', 'src'])(
    'keeps community pages under the static prefix %s',
    (slug) => {
      for (const path of ['overview', 'appearance/wallpaper', 'kanban/ticket/12']) {
        const response = canonicalWorkspaceResponse(
          new Request(`https://workspace.groupher.com/${slug}/${path}?lang=en`, {
            headers: { accept: 'text/html' },
          }),
        )
        expect(response?.headers.get('location')).toBe(
          `https://ws.groupher.com/${slug}/${path}?lang=en`,
        )
      }
    },
  )

  it.each(['groupher.com', 'groupher.localhost', 'groupher-feature.localhost'])(
    'redirects only page navigations on %s',
    (root) => {
      const response = canonicalWorkspaceResponse(
        new Request(`https://workspace.${root}/home/monitoring/mcp?day=2026-12-20`, {
          headers: { 'sec-fetch-mode': 'navigate' },
        }),
      )
      expect(response?.status).toBe(308)
      expect(response?.headers.get('location')).toBe(
        `https://ws.${root}/home/monitoring/mcp?day=2026-12-20`,
      )
    },
  )

  it.each([
    '/graphql',
    '/api/docs/import/previews',
    '/%61pi/docs/import/previews',
    '/api%2fdocs/import/previews',
    '/%5FserverFn/abc',
    '/_serverFn/abc',
    '/health',
    '/assets/main.js',
    '/@vite/client',
    '/@react-refresh',
    '/wallpaper/picture',
    '/icons/overview/extra',
    '/src/main.tsx',
  ])('rejects non-page routes even with navigation headers %s', (pathname) => {
    const response = canonicalWorkspaceResponse(
      new Request(`https://workspace.groupher.com${pathname}`, {
        headers: { 'sec-fetch-mode': 'navigate' },
      }),
    )
    expect(response?.status).toBe(404)
  })

  it('rejects write and data requests and passes the short hostname to the app', () => {
    for (const method of ['POST', 'PUT', 'PATCH', 'DELETE']) {
      expect(
        canonicalWorkspaceResponse(
          new Request('https://workspace.groupher.com/home/settings', { method }),
        )?.status,
      ).toBe(404)
    }
    expect(
      canonicalWorkspaceResponse(new Request('https://workspace.groupher.com/home/settings')),
    ).toMatchObject({ status: 404 })
    expect(
      canonicalWorkspaceResponse(new Request('https://ws.groupher.com/home/settings')),
    ).toBeUndefined()
  })
})
