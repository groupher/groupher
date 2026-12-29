import { useQuery } from '@tanstack/react-query'
import { useState } from 'react'

import { communitySubscriptionQueries } from '~/query/communitySubscription'
import Button from '~/ui/Buttons/Button'

import useSalon from './salon/subscription_page'

type TProps = { accountScope: string; community: string | null; onSelect: (slug: string) => void }

/** Pages the caller's subscriptions or a readable community's subscriber list. */
export default function SubscriptionPage({ accountScope, community, onSelect }: TProps) {
  const s = useSalon()
  const [page, setPage] = useState(1)
  const result = useQuery(communitySubscriptionQueries.page(accountScope, community, page))

  if (result.isPending) return <p role='status'>读取列表中</p>
  if (result.isError || !result.data) return <p role='alert'>暂时无法读取列表</p>

  const { entries, pageInfo } = result.data
  return (
    <div className={s.wrapper}>
      {entries.length === 0 && <p>暂无订阅</p>}
      <ul>
        {entries.map((entry) =>
          'slug' in entry ? (
            <li key={entry.slug}>
              <Button ghost onClick={() => onSelect(entry.slug)}>
                {entry.title}
              </Button>
            </li>
          ) : (
            <li key={entry.login}>{entry.nickname || entry.login}</li>
          ),
        )}
      </ul>
      <div className={s.actions}>
        <Button ghost disabled={page === 1} onClick={() => setPage(page - 1)}>
          上一页
        </Button>
        <Button ghost disabled={!pageInfo.hasNextPage} onClick={() => setPage(page + 1)}>
          下一页
        </Button>
      </div>
    </div>
  )
}
