import { useQuery } from '@tanstack/react-query'
import { type RefObject, useEffect, useState } from 'react'

import { browserGraphQLRequest } from '~/graphql/client'
import { viewerQueryKeys } from '~/query/key'
import type { TComment } from '~/spec'
import useAccount from '~/stores/account/hooks'

import { useCommentFeed } from '../pagination/context'
import S from '../schema'

const targetFromHash = (): string | null => {
  if (typeof window === 'undefined') return null
  const match = /^#comment-([1-9][0-9]*)$/.exec(window.location.hash)
  return match?.[1] ?? null
}

/** Fetches a linked Comment even when pagination has not loaded its page. */
export default function useCommentDeepLink(
  list: RefObject<HTMLDivElement | null>,
): TComment | null {
  const { accountScope, loading } = useAccount()
  const { collection } = useCommentFeed()
  const [target, setTarget] = useState(targetFromHash)
  const article = collection.article
  const [mountedTarget, setMountedTarget] = useState<Element | null>(null)
  const inPage = !!target && mountedTarget?.id === `comment-${target}`

  useEffect(() => {
    const root = list.current
    if (!root || !target) {
      setMountedTarget(null)
      return
    }

    // Nested replies mount independently when their parent expands or its page changes.
    const update = () => setMountedTarget(root.querySelector(`#comment-${target}`))
    update()
    const observer = new MutationObserver(update)
    observer.observe(root, { childList: true, subtree: true })
    return () => observer.disconnect()
  }, [list, target])

  useEffect(() => {
    const update = () => setTarget(targetFromHash())
    update()
    window.addEventListener('hashchange', update)
    return () => window.removeEventListener('hashchange', update)
  }, [])

  const targetQuery = useQuery({
    queryKey: [
      ...viewerQueryKeys.all,
      accountScope,
      'comment-deep-link',
      article.community,
      article.thread,
      article.innerId,
      target,
    ],
    enabled: !loading && Boolean(target && article.innerId && !inPage),
    staleTime: 0,
    gcTime: 0,
    retry: false,
    refetchOnMount: 'always',
    queryFn: async ({ signal }) => {
      const result = await browserGraphQLRequest(
        S.oneComment,
        {
          comment: { article, innerId: target! },
        },
        { signal },
      )
      return (result.oneComment ?? null) as TComment | null
    },
  })

  const loaded =
    targetQuery.isFetchedAfterMount && !targetQuery.isFetching && !targetQuery.isError
      ? targetQuery.data
      : null
  const overlay = !loading && loaded && target && !inPage ? loaded : null

  useEffect(() => {
    if (!target || (!inPage && !overlay)) return
    const frame = requestAnimationFrame(() => {
      ;(inPage ? mountedTarget : document.getElementById(`comment-${target}`))?.scrollIntoView({
        block: 'center',
      })
    })
    return () => cancelAnimationFrame(frame)
  }, [target, inPage, overlay, mountedTarget])

  return overlay
}
