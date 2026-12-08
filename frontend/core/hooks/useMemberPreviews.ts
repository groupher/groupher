'use client'

import { useQueries } from '@tanstack/react-query'

import { articlePathKey, type TArticlePath } from '~/query/articlePath'
import {
  memberPreviewQuery,
  memberPreviewRequests,
  type TMemberPreview,
} from '~/query/memberPreview'

/** Subscribes to confirmed keys visible in this view, including the current community binding. */
export default function useMemberPreviews(
  account: string,
  paths: readonly TArticlePath[],
  commentInnerId?: string,
  type?: TMemberPreview['type'],
) {
  const uniquePaths = [...new Map(paths.map((path) => [articlePathKey(path), path])).values()]
  const owners = useQueries({
    queries: uniquePaths.map((path) => memberPreviewRequests(account, path)),
  })
  const requests = owners.flatMap((owner, index) =>
    (owner.data || [])
      .filter(
        (request) => request.commentInnerId === commentInnerId && (!type || request.type === type),
      )
      .map((request) => ({ path: uniquePaths[index], request })),
  )
  const results = useQueries({
    queries: requests.map(({ path, request }) => memberPreviewQuery(account, path, request)),
  })
  const byPath = new Map<string, TMemberPreview[]>()
  for (const [index, { data }] of results.entries()) {
    if (!data) continue
    const key = articlePathKey(requests[index].path)
    const list = byPath.get(key) || []
    list.push(data)
    byPath.set(key, list)
  }
  return byPath
}
