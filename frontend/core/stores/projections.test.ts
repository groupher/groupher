import { ARTICLE_CAT, ARTICLE_ORDER } from '~/const/gtd'
import { LOCALE } from '~/const/i18n'
import { COMMUNITY_THREADS, THREAD_PATH } from '~/const/thread'
import type { TCommunityThread } from '~/spec'
import type { TArticleFilter } from '~/spec'
import setupArticleListStore from '~/stores/articleList'
import setupCommunityStore from '~/stores/community'
import setupLocaleStore from '~/stores/locale'
import type { TInit } from '~/stores/locale/spec'

describe('stores/community', () => {
  it('fills defaults and hydrates a confirmed Query projection', () => {
    const store = setupCommunityStore({ slug: 'home' })

    expect(store.slug).toBe('home')
    expect(store.title).toBe('')
    expect(store.threads).toEqual(COMMUNITY_THREADS)

    const threads: readonly TCommunityThread[] = [
      { slug: THREAD_PATH.POST, title: 'Posts', index: 2 },
      { slug: THREAD_PATH.ABOUT, title: 'About', index: 1 },
    ]

    store.hydrate({
      slug: 'home',
      title: 'Edge Community',
      // meta only supports count fields
      meta: {
        postsCount: 99999,
        docsCount: 0,
        changelogsCount: 1,
      },
      threads,
      contributesDigest: [1, 2, 3],
      subscribersCount: 99999,
    })

    expect(store.title).toBe('Edge Community')
    expect(store.meta).toEqual({
      postsCount: 99999,
      docsCount: 0,
      changelogsCount: 1,
    })
    expect(store.threads).toEqual(threads)
  })
})

describe('stores/articleList', () => {
  it('updates active filters only when keys exist and supports commit with complex data', () => {
    const store = setupArticleListStore()

    expect(store.activeCat).toBeNull()
    expect(store.activeOrder).toBeNull()

    store.updateActiveFilter({ cat: ARTICLE_CAT.BUG } satisfies TArticleFilter)
    expect(store.activeCat).toBe(ARTICLE_CAT.BUG)
    expect(store.activeOrder).toBeNull()

    // only order updates; cat remains
    store.updateActiveFilter({ order: ARTICLE_ORDER.UPVOTES } satisfies TArticleFilter)
    expect(store.activeCat).toBe(ARTICLE_CAT.BUG)
    expect(store.activeOrder).toBe(ARTICLE_ORDER.UPVOTES)
  })
})

describe('stores/locale', () => {
  it('updates locale and localeData', () => {
    const init: TInit = {
      locale: LOCALE.EN,
      localeData: JSON.stringify({ hello: 'Hello' }),
    }

    const store = setupLocaleStore(init)

    expect(store.locale).toBe(LOCALE.EN)
    expect(JSON.parse(store.localeData).hello).toBe('Hello')

    store.setLocale(LOCALE.ZH)
    store.setLocaleData(JSON.stringify({ hello: '你好', empty: '' }))

    expect(store.locale).toBe(LOCALE.ZH)
    expect(JSON.parse(store.localeData).hello).toBe('你好')
  })
})
