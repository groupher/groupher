import { describe, expect, it } from 'vitest'

import { MENU_VIEW } from '../constant'
import {
  activeMenuItem,
  menuViewForPath,
  updateReturnPaths,
  validReturnPath,
  resolveReturnPath,
  resolveMenuTarget,
  resolveTabHref,
  workspaceTabForPath,
  workspaceCommunityRootHref,
} from './navigation'

describe('Workspace menu route ownership', () => {
  it.each([
    ['/home/post/content', MENU_VIEW.POST],
    ['/home/post/layout', MENU_VIEW.SETTINGS],
    ['/home/doc/cover', MENU_VIEW.DOC],
    ['/home/doc/layout/faq', MENU_VIEW.SETTINGS],
    ['/home/doc/editor', MENU_VIEW.DOC],
    ['/home/kanban/content', MENU_VIEW.KANBAN],
    ['/home/settings', MENU_VIEW.SETTINGS],
    ['/home/monitoring/logs', MENU_VIEW.MAIN],
  ])('resolves %s as %s', (pathname, expected) => {
    expect(menuViewForPath(pathname)).toBe(expected)
  })

  it('keeps queries and fragments separate from route ownership', () => {
    expect(menuViewForPath('/acme/post/content')).toBe(MENU_VIEW.POST)
    expect(menuViewForPath('/acme/doc/editor')).toBe(MENU_VIEW.DOC)
    expect(menuViewForPath('/acme/unknown')).toBe(MENU_VIEW.MAIN)
  })

  it('selects the Docs layout setting for the FAQ layout', () => {
    expect(activeMenuItem('/home/doc/layout/faq', 'doc/layout/cover')).toBe(true)
  })

  it('keeps CMS and Settings return records independent', () => {
    const cms = { href: '/home/cms', view: MENU_VIEW.MAIN }
    const post = { href: '/home/post/content?tab=latest#top', view: MENU_VIEW.POST }
    const settings = { href: '/home/post/layout', view: MENU_VIEW.SETTINGS }
    const theme = { href: '/home/appearance/theme', view: MENU_VIEW.SETTINGS }
    const first = updateReturnPaths({}, cms, post)
    const second = updateReturnPaths(first, post, settings)
    expect(second).toEqual({ post: cms.href })
    const third = updateReturnPaths(second, settings, theme)
    expect(third).toBe(second)
    expect(updateReturnPaths(third, theme, post)).toEqual({ post: cms.href })
  })

  it('consumes a channel return source without creating a return cycle', () => {
    const post = { href: '/home/post/content', view: MENU_VIEW.POST }
    const doc = { href: '/home/doc/editor', view: MENU_VIEW.DOC }
    const paths = updateReturnPaths({}, post, doc)
    expect(paths).toEqual({ doc: post.href })
    expect(updateReturnPaths(paths, doc, post)).toEqual({})
  })

  it('opens a community through its permission-aware root', () => {
    expect(workspaceCommunityRootHref('home', '?lang=en&mode=demo&docId=1')).toBe('/home?lang=en')
  })

  it('rejects cross-community and same-view return paths', () => {
    expect(validReturnPath('/other/doc/editor', 'home', MENU_VIEW.SETTINGS)).toBe(false)
    expect(validReturnPath('//external/home', 'home', MENU_VIEW.SETTINGS)).toBe(false)
    expect(validReturnPath('/home/settings', 'home', MENU_VIEW.SETTINGS)).toBe(false)
    expect(
      validReturnPath('/home/monitoring/logs?filter=a#finding', 'home', MENU_VIEW.SETTINGS),
    ).toBe(true)
  })

  it('restores the exact Monitor evidence address while discarding an unauthorized source', () => {
    const evidence = '/home/monitoring/mcp?finding=123&window=7d#evidence'
    expect(
      resolveTabHref('insights', evidence, 'home', '', (path) => path === 'monitoring/mcp'),
    ).toBe(evidence)
    expect(resolveTabHref('insights', evidence, 'home', '', (path) => path === 'analysis')).toBe(
      '/home/analysis',
    )
  })

  it('omits back when the only destination is Settings', () => {
    expect(
      resolveReturnPath(['/home/settings'], 'home', MENU_VIEW.SETTINGS, () => true),
    ).toBeUndefined()
  })

  it.each([
    ['/home/overview', 'home'],
    ['/home/review-queue', 'home'],
    ['/home/favorites', 'home'],
    ['/home/cms', 'cms'],
    ['/home/post/content', 'cms'],
    ['/home/doc/import', 'cms'],
    ['/home/import-export', 'cms'],
    ['/home/analysis', 'insights'],
    ['/home/monitoring/api', 'insights'],
    ['/home/activity', 'insights'],
    ['/home/post/layout', 'settings'],
    ['/home/doc/layout/faq', 'settings'],
    ['/home/appearance/wallpaper', 'settings'],
    ['/home/rss', 'settings'],
  ])('maps %s to %s', (path, tab) => {
    expect(workspaceTabForPath(path)).toBe(tab)
  })

  it('validates remembered addresses against tab, community and permission', () => {
    const allowed = (path: string) => path === 'cms' || path === 'doc/editor'
    expect(resolveTabHref('cms', '/home/doc/editor?docId=1#body', 'home', '', allowed)).toBe(
      '/home/doc/editor?docId=1#body',
    )
    expect(resolveTabHref('cms', '/other/doc/editor?docId=1', 'home', '', allowed)).toBe(
      '/home/cms',
    )
    expect(resolveTabHref('cms', '/home/appearance/theme', 'home', '', allowed)).toBe('/home/cms')
  })

  it('opens Doc Import when the editor is unavailable', () => {
    expect(resolveMenuTarget('doc', (path) => path === 'doc/import')).toBe('doc/import')
    expect(resolveMenuTarget('doc', () => true)).toBe('doc/editor')
    expect(resolveMenuTarget('doc', () => false)).toBeUndefined()
  })
})
