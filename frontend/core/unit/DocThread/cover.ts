import type { DocCoverQuery } from '~/graphql/generated/graphql'
import type { TDocCoverCardItem, TDocCovers } from '~/unit/DocCovers/spec'

import { collectionHref } from './helper'

/** 将公开与管理端的封面节点转换为统一展示类型，保留节点定位和锚点。 */
export function collectionCover(
  cover: DocCoverQuery['docCover'] | undefined,
  slug: string,
): TDocCovers {
  if (!cover) return { cards: [], pinnedDocs: [] }
  return {
    cards: cover.cards.map((card) => ({
      ...card,
      appearance: card.appearance as TDocCovers['cards'][number]['appearance'],
      items: card.items.flatMap<TDocCoverCardItem>((item) => {
        const base = {
          ...item,
          href: collectionHref(item.href, slug),
          marker: item.marker as TDocCoverCardItem['marker'],
        }
        if (item.type === 'GROUP')
          return [{ ...base, type: 'group', leafCount: item.leafCount ?? 0 }]
        if (item.type === 'PAGE' && item.docId)
          return [{ ...base, type: 'page', docId: item.docId }]
        if (item.type === 'LINK') return [{ ...base, type: 'link' }]
        return []
      }),
    })),
    pinnedDocs: cover.pinnedDocs.map((pin) => ({
      ...pin,
      href: collectionHref(pin.href, slug),
      appearance: pin.appearance as TDocCovers['pinnedDocs'][number]['appearance'],
      doc: {
        ...pin.doc,
        title: pin.doc.title ?? '',
        thumbnail: pin.doc.thumbnail as TDocCovers['pinnedDocs'][number]['doc']['thumbnail'],
      },
    })),
  }
}
