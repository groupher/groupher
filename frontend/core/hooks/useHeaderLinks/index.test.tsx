import { renderHook } from '@testing-library/react'

import { DEFAULT_ENABLE } from '~/const/dashboard'
import { DASHBOARD_LINK_TYPE } from '~/const/dashboard_link'
import { ROUTE } from '~/const/route'
import { THREAD_PATH } from '~/const/thread'
import { makeStoreWrapper } from '~/hooks/__test__/makeStoreWrapper'
import useHeaderLinks from '~/hooks/useHeaderLinks'
import { MORE_TAB } from '~/hooks/useHeaderLinks/constant'
import { isMoreTabGroup } from '~/hooks/useHeaderLinks/helper'
import usePublicThreads from '~/hooks/usePublicThreads'
import type { TCommunityThread, TNameAlias, TLinkItem } from '~/spec'

describe('Header links and public threads', () => {
  const threads: readonly TCommunityThread[] = [
    { slug: THREAD_PATH.POST, title: 'Posts', index: 1 },
    { slug: THREAD_PATH.ABOUT, title: 'About', index: 2 },
    { slug: THREAD_PATH.DOC, title: 'Docs', index: 3 },
  ]

  const nameAlias = [
    { group: 'kanban', slug: THREAD_PATH.POST, name: 'Ideas' },
    { group: 'kanban', slug: THREAD_PATH.ABOUT, name: 'About (alias)' },
  ] satisfies readonly TNameAlias[]

  function navigation(headerLinks: TLinkItem[]) {
    const wrapper = makeStoreWrapper({
      community: { slug: 'acme', threads },
      dashboard: { enable: { ...DEFAULT_ENABLE, doc: false }, headerLinks, nameAlias },
    })
    const { result } = renderHook(
      () => ({
        threads: usePublicThreads(),
        links: useHeaderLinks().getCustomLinks(),
      }),
      { wrapper },
    )
    return result.current
  }

  it('keeps ABOUT on the main axis without custom links and applies enable and aliases', () => {
    const { threads, links } = navigation([])
    const slugs = threads.map((t) => t.slug)
    expect.soft(slugs).toContain(THREAD_PATH.POST)
    expect.soft(slugs).not.toContain(THREAD_PATH.DOC)
    expect.soft(slugs).toContain(THREAD_PATH.ABOUT)
    expect.soft(threads.find((t) => t.slug === THREAD_PATH.POST)?.title).toBe('Ideas')
    expect(
      links.some((l) => l.type === DASHBOARD_LINK_TYPE.LINK && l.url === `/acme/${ROUTE.ABOUT}`),
    ).toBe(false)
    expect(links.some(isMoreTabGroup)).toBe(false)
  })

  it('moves ABOUT from the main axis to MORE when a custom link exists', () => {
    const { threads, links } = navigation([
      { id: 'docs', type: DASHBOARD_LINK_TYPE.LINK, title: 'Docs', url: '/docs' },
    ])
    expect.soft(threads.map((t) => t.slug)).not.toContain(THREAD_PATH.ABOUT)
    expect(links.find(isMoreTabGroup)?.links.some((l) => l.url === `/acme/${ROUTE.ABOUT}`)).toBe(
      true,
    )
  })

  it('keeps ABOUT when persisted data only contains system ABOUT', () => {
    const { threads } = navigation([
      { id: 'about-menu', type: DASHBOARD_LINK_TYPE.LINK, title: 'About menu', url: '/acme/about' },
    ])
    const slugs = threads.map((t) => t.slug)
    expect.soft(slugs).toContain(THREAD_PATH.POST)
    expect.soft(slugs).not.toContain(THREAD_PATH.DOC)
    expect.soft(slugs).toContain(THREAD_PATH.ABOUT)
  })

  it('drops persisted ABOUT links from custom links', () => {
    const wrapper = makeStoreWrapper({
      community: { slug: 'acme', threads: [] },
      dashboard: {
        headerLinks: [
          {
            id: 'about-custom',
            type: DASHBOARD_LINK_TYPE.LINK,
            title: 'About menu',
            url: '/acme/about',
          },
        ],
      },
    })

    const { result } = renderHook(() => useHeaderLinks(), { wrapper })
    const custom = result.current.getCustomLinks()
    const aboutLinks = custom.filter(
      (l) =>
        (l.type === DASHBOARD_LINK_TYPE.LINK && l.url === '/acme/about') ||
        (isMoreTabGroup(l) && l.links.some((item) => item.url === '/acme/about')),
    )

    expect(aboutLinks).toHaveLength(0)
    expect(custom.some((l) => l.type === DASHBOARD_LINK_TYPE.LINK && l.url === '/acme/about')).toBe(
      false,
    )
  })

  it('keeps custom MORE links before fixed system links', () => {
    const wrapper = makeStoreWrapper({
      community: { slug: 'acme', threads: [] },
      dashboard: {
        headerLinks: [
          {
            id: 'custom:more',
            type: DASHBOARD_LINK_TYPE.GROUP,
            title: MORE_TAB.TITLE_KEY,
            links: [{ id: 'community', title: 'Community', url: '/community' }],
          },
        ],
      },
    })

    const { result } = renderHook(() => useHeaderLinks(), { wrapper })
    const more = result.current.getCustomLinks().find(isMoreTabGroup)

    expect(more?.links.map((link) => link.id)).toEqual(['community', MORE_TAB.ABOUT_ID])
  })

  it('drops persisted MORE when it only contains system links', () => {
    const wrapper = makeStoreWrapper({
      community: { slug: 'acme', threads: [] },
      dashboard: {
        headerLinks: [
          {
            id: 'custom:more',
            type: DASHBOARD_LINK_TYPE.GROUP,
            title: MORE_TAB.TITLE_KEY,
            links: [{ id: 'about', title: 'About', url: '/acme/about' }],
          },
        ],
      },
    })

    const { result } = renderHook(() => useHeaderLinks(), { wrapper })
    const more = result.current.getCustomLinks().find(isMoreTabGroup)

    expect(more).toBeUndefined()
  })

  it('ignores legacy flat header link data', () => {
    const wrapper = makeStoreWrapper({
      community: { slug: 'acme', threads: [] },
      dashboard: {
        headerLinks: [
          {
            id: 'legacy',
            title: 'Legacy',
            link: '/legacy',
            group: 'Legacy Group',
            groupIndex: 0,
            index: 0,
          },
        ] as never,
      },
    })

    const { result } = renderHook(() => useHeaderLinks(), { wrapper })

    expect(result.current.getCustomLinks()).toEqual([])
  })
})
