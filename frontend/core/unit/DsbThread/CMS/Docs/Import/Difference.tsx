import { useQuery } from '@tanstack/react-query'
import { useEffect, useState } from 'react'

import { browserGraphQLRequest } from '~/graphql/client'
import useTrans from '~/hooks/useTrans'
import useAccount from '~/stores/account/hooks'
import useCommunity from '~/stores/community/hooks'

import S from './schema'
import type { TImportOperation, TReview } from './spec'

const dimensions = {
  articleTitle: 'dsb.doc.bulk_import.job.articleTitle',
  body: 'dsb.doc.bulk_import.job.body',
  navigation: 'dsb.doc.bulk_import.job.navigation',
  assets: 'dsb.doc.bulk_import.job.assets',
} as const
const sides = {
  base: 'dsb.doc.bulk_import.job.base',
  source: 'dsb.doc.bulk_import.job.source',
  local: 'dsb.doc.bulk_import.job.local',
} as const

export default function Difference({ review, row }: { review: TReview; row: TImportOperation }) {
  const { t } = useTrans()
  const { accountScope } = useAccount()
  const { slug: community } = useCommunity()
  const [open, setOpen] = useState(false)
  const [expired, setExpired] = useState(false)
  const { jobId, planRevision, expiresAt } = review
  const { targetKey, sourceCollectionKey, nodeKey, contentKey } = row
  const variables = {
    community,
    jobId,
    planRevision,
    targetKey,
    sourceCollectionKey,
    nodeKey,
    contentKey,
  }
  const available = !!accountScope && !expired && Date.parse(expiresAt) > Date.now()
  const query = useQuery({
    queryKey: ['docs-import-difference', accountScope, variables, open, expired],
    enabled: open && available,
    retry: false,
    gcTime: 0,
    queryFn: async ({ signal }) => {
      const result = await browserGraphQLRequest(S.difference, variables, {
        accountScope: accountScope ?? undefined,
        signal,
      })
      return result.docImportDifference
    },
  })
  useEffect(() => {
    if (!open) return
    const timeout = setTimeout(
      () => setExpired(true),
      Math.max(0, Date.parse(expiresAt) - Date.now()),
    )
    return () => clearTimeout(timeout)
  }, [open, expiresAt])

  const data = open && available && !query.isError && !query.isFetching ? query.data : null
  return (
    <details onToggle={(event) => setOpen(event.currentTarget.open)}>
      <summary>{t('dsb.doc.bulk_import.job.difference')}</summary>
      {open && (!available || query.isError) && (
        <p role='alert'>{t('dsb.doc.bulk_import.job.differenceFailed')}</p>
      )}
      {open && available && query.isFetching && <p>{t('dsb.doc.bulk_import.job.loading')}</p>}
      {data &&
        (Object.keys(dimensions) as (keyof typeof dimensions)[]).map((part) => (
          <section key={part}>
            <h4>{t(dimensions[part])}</h4>
            <div className='grid gap-3 md:grid-cols-3'>
              {(Object.keys(sides) as (keyof typeof sides)[]).map((side) => {
                const { status, truncated, value } = data[part][side]
                return (
                  <div key={side}>
                    <h5>{t(sides[side])}</h5>
                    {status === 'available' && value != null ? (
                      <pre className='break-all whitespace-pre-wrap'>
                        {typeof value === 'string' ? value : JSON.stringify(value, null, 2)}
                      </pre>
                    ) : (
                      <span>
                        {t(
                          status === 'absent'
                            ? 'dsb.doc.bulk_import.job.absent'
                            : status === 'expired'
                              ? 'dsb.doc.bulk_import.job.expired'
                              : 'dsb.doc.bulk_import.job.unavailable',
                        )}
                      </span>
                    )}
                    {truncated && <p role='status'>{t('dsb.doc.bulk_import.job.truncated')}</p>}
                  </div>
                )
              })}
            </div>
          </section>
        ))}
    </details>
  )
}
