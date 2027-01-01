import { renderHook } from '@testing-library/react'

import { COLOR } from '~/const/colors'
import { DEFAULT_ENABLE } from '~/const/dashboard'
import {
  AVATAR_LAYOUT,
  BRAND_LAYOUT,
  BROADCAST_ARTICLE_LAYOUT,
  BROADCAST_LAYOUT,
  CHANGELOG_LAYOUT,
  COMMUNITY_LAYOUT,
  FOOTER_LAYOUT,
  KANBAN_CARD_LAYOUT,
  KANBAN_LAYOUT,
  NAV_ACTIVE_LAYOUT,
  POST_LAYOUT,
  TAG_LAYOUT,
} from '~/const/layout'
import { SOCIAL_LIST } from '~/const/social'
import { KANBAN_BOARD } from '~/const/thread'
import { makeStoreWrapper } from '~/hooks/__test__/makeStoreWrapper'
import useAboutInfo from '~/hooks/useAboutInfo'
import useBroadcast from '~/hooks/useBroadcast'
import useEnable from '~/hooks/useEnable'
import useFooterLinks from '~/hooks/useFooterLinks'
import useKanbanBgColors from '~/hooks/useKanbanBgColors'
import useLayout from '~/hooks/useLayout'
import useNameAlias from '~/hooks/useNameAlias'
import useSEO from '~/hooks/useSEO'
import type { TNameAlias } from '~/spec'
import useDsb from '~/stores/dsb/hooks'

describe('Dashboard projections', () => {
  it('reads layout, visibility, metadata and links from the same confirmed dashboard', () => {
    const wrapper = makeStoreWrapper({
      dashboard: {
        homepage: 'https://example.com',
        city: 'chengdu,beijing',
        techstack: 'elixir,react',
        socialLinks: [{ type: SOCIAL_LIST.GITHUB, link: 'https://github.com/x' }],
        mediaReports: [{ index: 1, favicon: '', siteName: 'x', title: 'x', url: 'https://x' }],
        broadcastEnable: true,
        broadcastBg: COLOR.BLACK,
        broadcastLayout: BROADCAST_LAYOUT.DEFAULT,
        broadcastArticleEnable: false,
        broadcastArticleBg: COLOR.RED,
        broadcastArticleLayout: BROADCAST_ARTICLE_LAYOUT.DEFAULT,
        enable: { ...DEFAULT_ENABLE, doc: false },
        seoEnable: true,
        ogTitle: 'OG title',
        twTitle: 'TW title',
        nameAlias: [
          { group: 'kanban', slug: 'post', name: 'Ideas' },
          { group: 'misc', slug: 'doc', name: 'Docs' },
        ] satisfies readonly TNameAlias[],
        kanbanBgColors: [COLOR.BLACK, COLOR.YELLOW, COLOR.PURPLE],
        footerLayout: FOOTER_LAYOUT.GROUP,
        footerLinks: [
          {
            id: 'links',
            type: 'GROUP',
            title: 'Links',
            links: [{ id: 'github', title: 'GitHub', url: 'https://x' }],
          },
        ],
        footerOnelineLinks: [],
        avatarLayout: AVATAR_LAYOUT.SQUARE,
        communityLayout: COMMUNITY_LAYOUT.CLASSIC,
        brandLayout: BRAND_LAYOUT.BOTH,
        tagLayout: TAG_LAYOUT.HASH,
        navActiveLayout: NAV_ACTIVE_LAYOUT.SOFT_BG,
        postLayout: POST_LAYOUT.QUORA,
        kanbanLayout: KANBAN_LAYOUT.CLASSIC,
        kanbanCardLayout: KANBAN_CARD_LAYOUT.SIMPLE,
        kanbanBoards: [KANBAN_BOARD.TODO, KANBAN_BOARD.WIP, KANBAN_BOARD.DONE],
        changelogLayout: CHANGELOG_LAYOUT.CLASSIC,
      },
    })

    const { result } = renderHook(
      () => ({
        layout: useLayout(),
        about: useAboutInfo(),
        broadcast: useBroadcast(),
        enable: useEnable(),
        seo: useSEO(),
        kanban: useNameAlias('kanban'),
        all: useNameAlias(''),
        colors: useKanbanBgColors(),
        footer: useFooterLinks(),
      }),
      { wrapper },
    )
    expect
      .soft(result.current.layout.avatarLayout, 'useLayout: layout.avatarLayout')
      .toBe(AVATAR_LAYOUT.SQUARE)
    expect
      .soft(result.current.layout.navActiveLayout, 'useLayout: layout.navActiveLayout')
      .toBe(NAV_ACTIVE_LAYOUT.SOFT_BG)
    expect
      .soft(result.current.layout.postLayout, 'useLayout: layout.postLayout')
      .toBe(POST_LAYOUT.QUORA)
    expect
      .soft(result.current.layout.kanbanBoards, 'useLayout: layout.kanbanBoards')
      .toEqual([KANBAN_BOARD.TODO, KANBAN_BOARD.WIP, KANBAN_BOARD.DONE])
    expect
      .soft(result.current.about.homepage, 'useAboutInfo: about.homepage')
      .toBe('https://example.com')
    expect
      .soft(result.current.about.cities, 'useAboutInfo: about.cities')
      .toEqual(['chengdu', 'beijing'])
    expect
      .soft(result.current.about.techstacks, 'useAboutInfo: about.techstacks')
      .toEqual(['elixir', 'react'])
    expect
      .soft(result.current.broadcast.broadcastEnable, 'useBroadcast: broadcast.broadcastEnable')
      .toBe(true)
    expect
      .soft(result.current.broadcast.broadcastBg, 'useBroadcast: broadcast.broadcastBg')
      .toBe(COLOR.BLACK)
    expect.soft(result.current.enable.post, 'useEnable: enable.post').toBe(true)
    expect.soft(result.current.enable.doc, 'useEnable: enable.doc').toBe(false)
    expect.soft(result.current.seo.seoEnable, 'useSEO: seo.seoEnable').toBe(true)
    expect.soft(result.current.seo.ogTitle, 'useSEO: seo.ogTitle').toBe('OG title')
    expect.soft(result.current.seo.twTitle, 'useSEO: seo.twTitle').toBe('TW title')
    expect.soft(result.current.kanban.post?.name, 'useNameAlias: kanban.post.name').toBe('Ideas')
    expect.soft(result.current.kanban.doc, 'useNameAlias: kanban.doc').toBeUndefined()
    expect.soft(result.current.all.doc?.name, 'useNameAlias: all.doc.name').toBe('Docs')
    expect
      .soft(result.current.colors, 'useKanbanBgColors: colors')
      .toEqual([COLOR.BLACK, COLOR.YELLOW, COLOR.PURPLE])
    expect.soft(result.current.footer.links, 'useFooterLinks: footer.links').toHaveLength(1)
    expect
      .soft(result.current.footer.links[0]?.title, 'useFooterLinks: footer.links[0].title')
      .toBe('Links')
  })

  it('reads configuration without exposing editor actions', () => {
    const wrapper = makeStoreWrapper({ dashboard: { footerLinks: [] } })
    const { result } = renderHook(() => useDsb(), { wrapper })

    expect(result.current.footerLinks).toEqual([])
    expect('commit' in result.current).toBe(false)
  })
})
