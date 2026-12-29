import { useQuery } from '@tanstack/react-query'
import { useId, useState } from 'react'

import { browserGraphQLRequest } from '~/graphql/client'
import { viewerQueryKeys } from '~/query/key'
import { widgetAnnotationSummary, widgetCommentSource } from '~/schemas/pages/post'
import useAccount from '~/stores/account/hooks'

type Props = { site?: string | null; community: string; innerId: string; commentInnerId?: string }

export default function WidgetSourceLabel({ site, community, innerId, commentInnerId }: Props) {
  const [open, setOpen] = useState(false)
  const tooltipId = useId()
  const { accountScope, loading } = useAccount()
  const { data, isFetching, isError } = useQuery({
    queryKey: [
      ...viewerQueryKeys.all,
      accountScope ?? 'anonymous',
      'widget-source-summary',
      community,
      innerId,
      commentInnerId,
    ],
    enabled: open && !loading && Boolean(community && innerId),
    staleTime: 0,
    gcTime: 0,
    queryFn: async ({ signal }) => {
      const article = { community, innerId, thread: 'POST' as const }
      const options = { signal, accountScope: accountScope ?? undefined }
      if (commentInnerId) {
        const result = await browserGraphQLRequest(
          widgetCommentSource,
          {
            community,
            comment: { article, innerId: commentInnerId },
          },
          options,
        )
        return result.oneComment ? { ...result.oneComment, widgetAnnotationSummary: null } : null
      }
      const result = await browserGraphQLRequest(
        widgetAnnotationSummary,
        { community, article },
        options,
      )
      return result.post ? { ...result.post, widgetSite: site } : null
    },
  })
  const detail = loading || isFetching || isError ? null : data
  const environment = detail?.widgetEnvironment
  const note = detail?.widgetAnnotationSummary
  const host = site ?? detail?.widgetSite

  return (
    <span
      className='relative inline-flex'
      onMouseEnter={() => setOpen(true)}
      onMouseLeave={() => setOpen(false)}
    >
      <button
        type='button'
        className='text-digest rounded px-1 text-xs'
        aria-describedby={open && (host || note) ? tooltipId : undefined}
        onFocus={() => setOpen(true)}
        onBlur={() => setOpen(false)}
        onClick={() => setOpen(true)}
        onKeyDown={(event) => {
          if (event.key === 'Escape') setOpen(false)
        }}
      >
        Widget
      </button>
      {open && (host || note) && (
        <span
          id={tooltipId}
          role='tooltip'
          className='absolute top-full z-10 grid w-max max-w-64 gap-1 rounded bg-black px-2 py-1 text-xs text-white'
        >
          {detail?.widgetSiteName && <strong>{detail.widgetSiteName}</strong>}
          {host && <span>{host}</span>}
          {note && <span>{note}</span>}
          {environment && (
            <span>
              {[
                environment.browser,
                environment.os,
                environment.width &&
                  environment.height &&
                  `${environment.width} × ${environment.height}`,
                environment.appVersion,
              ]
                .filter(Boolean)
                .join(' · ')}
            </span>
          )}
        </span>
      )}
    </span>
  )
}
