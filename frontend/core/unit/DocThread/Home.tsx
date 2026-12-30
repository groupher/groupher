import { Link } from '~/platform'
import useCommunity from '~/stores/community/hooks'
import DocCovers from '~/unit/DocCovers'
import FaqList from '~/unit/FaqList'

import { useDocCollection } from './collection'
import { collectionHref } from './helper'
import useSalon from './salon'
import Item from './Tree/Item'
import useLogic from './useLogic'
import usePublicTree from './usePublicTree'

export default function Home() {
  const s = useSalon()
  const { slug: community } = useCommunity()
  const { selected, collections } = useDocCollection()
  const pins = usePublicTree().tabs.flatMap((tab) => tab.pins)
  const { layout, faqLayout, docFaq, docCoversData } = useLogic()

  return (
    <div className={s.wrapper}>
      {collections.length > 1 && (
        <nav className={s.collections} aria-label='文档集合'>
          {collections.map((item) => (
            <Link
              key={item.id}
              href={collectionHref(`/${community}/doc`, item.slug)}
              navigation='router'
              aria-current={item.id === selected.id ? 'page' : undefined}
              className={item.id === selected.id ? s.activeCollection : s.collection}
            >
              {item.title}
            </Link>
          ))}
        </nav>
      )}
      {pins.length > 0 && (
        <nav className={s.collections} aria-label='Docs pins'>
          {pins.map((pin) => (
            <Item key={pin.id} item={pin} />
          ))}
        </nav>
      )}
      <DocCovers layout={layout} data={docCoversData} />

      <div className={s.divider} />

      <div className={s.faqs}>
        <FaqList layout={faqLayout} docFaq={docFaq} />
      </div>
    </div>
  )
}
