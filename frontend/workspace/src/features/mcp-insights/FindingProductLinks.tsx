import { useRouter } from '@tanstack/react-router'

import useTrans from '~/hooks/useTrans'
import Link from '~/platform/Link'

import { utcTime } from './format'
import { productHref, type ProductType, productTypes } from './product'
import useSalon from './salon'

type ProductLink = {
  productType: ProductType
  communitySlug: string
  targetRef: string
  href?: string | null
  insertedAt: string
}

export default function FindingProductLinks({ entries }: { entries: ProductLink[] }) {
  const s = useSalon()
  const { t, locale } = useTrans()
  const { origin } = useRouter()

  if (!entries.length) return null

  return (
    <section className='space-y-3'>
      <h3 className={s.title}>{t('mcp_insights.linked_items')}</h3>
      <ul className={s.list}>
        {entries.map((entry) => {
          const label = productTypes.find(([value]) => value === entry.productType)?.[1]
          const href = productHref(entry.href, entry.productType, origin)
          const target = `${label ? t(`mcp_insights.${label}`) : entry.productType} · ${entry.communitySlug} · ${entry.targetRef}`

          return (
            <li
              key={entry.productType + ':' + entry.communitySlug + ':' + entry.targetRef}
              className={s.listItem}
            >
              {href ? (
                <Link href={href} className={s.link} navigation='document'>
                  {target}
                </Link>
              ) : (
                <span>{target}</span>
              )}
              <time className={s.text} dateTime={entry.insertedAt}>
                {utcTime(entry.insertedAt, locale)} UTC
              </time>
            </li>
          )
        })}
      </ul>
    </section>
  )
}
