import type { ResultOf } from '@graphql-typed-document-node/core'

import useTrans from '~/hooks/useTrans'

import type { communityApiStats } from './queries'
import useSalon from './salon/api'

type TBucket = NonNullable<
  ResultOf<typeof communityApiStats>['communityApiStats']
>['buckets'][number]

export default function ApiTimeChart({ buckets }: { buckets: readonly TBucket[] }) {
  const s = useSalon()
  const { t, locale } = useTrans()
  if (buckets.filter((bucket) => bucket.total != null).length < 2) return null
  const maximum = Math.max(
    1,
    ...buckets.flatMap((bucket) => (bucket.total == null ? [] : [bucket.total])),
  )
  const x = (index: number) => 8 + (index * 944) / Math.max(1, buckets.length - 1)
  const y = (value: number) => 140 - (value * 124) / maximum
  let connected = false
  const path = buckets
    .map((bucket, index) => {
      if (bucket.total == null) {
        connected = false
        return ''
      }
      const command = connected ? 'L' : 'M'
      connected = true
      return `${command}${x(index)},${y(bucket.total)}`
    })
    .join(' ')
  const time = (value: string) =>
    new Date(value).toLocaleTimeString(locale, {
      hour: '2-digit',
      minute: '2-digit',
      timeZoneName: 'shortOffset',
    })
  return (
    <figure className={s.chart}>
      <figcaption className={s.note}>{t('monitor.requestTrend')}</figcaption>
      <svg
        viewBox='0 0 960 152'
        className={s.chartSvg}
        role='img'
        aria-label={t('monitor.requestTrend')}
      >
        <path d={path} fill='none' stroke='var(--color-primary-custom)' strokeWidth='2' />
        {buckets.map((bucket, index) =>
          bucket.total == null ? null : (
            <circle
              key={bucket.windowStart}
              cx={x(index)}
              cy={y(bucket.total)}
              r='2.5'
              fill='var(--color-primary-custom)'
            >
              <title>
                {time(bucket.windowStart)} · {bucket.total}
              </title>
            </circle>
          ),
        )}
      </svg>
      <div className={s.chartAxis}>
        <span>{time(buckets[0].windowStart)}</span>
        <span>{time(buckets.at(-1)!.windowEnd)}</span>
      </div>
      {buckets.some((bucket) => bucket.total == null) && (
        <p className={s.note}>{t('monitor.missingBuckets')}</p>
      )}
    </figure>
  )
}
