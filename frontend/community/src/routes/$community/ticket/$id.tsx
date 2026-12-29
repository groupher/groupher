import RestrictedResource from '@community/components/RestrictedResource'
import { communityQueries } from '@community/query/queries'
import { loadResourceWithStatus } from '@community/query/restrictedResource'
import { communityPublicPath } from '@community/server/public-path'
import { useQuery } from '@tanstack/react-query'
import { createFileRoute, notFound } from '@tanstack/react-router'
import { useEffect, useState, useSyncExternalStore } from 'react'

import useTrans from '~/hooks/useTrans'
import { Link } from '~/platform'
import { ticketSourceHref } from '~/query/ticketSourcePath'
import type { TTicket } from '~/spec'
import useAccount from '~/stores/account/hooks'
import useCommunity from '~/stores/community/hooks'
import PostSubscription from '~/unit/CommunitySubscription/PostSubscription'
import Summary from '~/unit/KanbanThread/Feedback/Summary'
import MentionsGraph from '~/unit/MentionsGraph'

const STATUS_LABEL = {
  TODO: 'article.status.todo',
  WIP: 'article.status.wip',
  DONE: 'article.status.done',
} as const

export const Route = createFileRoute('/$community/ticket/$id')({
  loader: async ({ context, params }) => {
    const innerId = Number(params.id)
    const numbered = Number.isInteger(innerId) && innerId > 0
    if (
      !numbered &&
      !/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(params.id)
    ) {
      throw notFound()
    }
    const { resource: ticket, restricted } = await loadResourceWithStatus(
      () =>
        numbered
          ? context.queryClient.fetchQuery({
              ...communityQueries.ticket(params.community, innerId),
              staleTime: 0,
            })
          : Promise.resolve(null),
      params.community,
      { type: 'TICKET', articleInnerId: params.id },
    )
    if (restricted) return { ticket: null, restricted }
    if (!ticket) throw notFound()
    return { ticket: ticket as unknown as TTicket, restricted: null }
  },
  head: ({ loaderData, params, matches }) => ({
    meta:
      loaderData?.ticket?.title || loaderData?.restricted?.title
        ? [{ title: loaderData.ticket?.title || loaderData.restricted?.title || '' }]
        : [],
    links: [
      {
        rel: 'canonical',
        href: communityPublicPath(params.community, `/ticket/${params.id}`, matches),
      },
    ],
  }),
  component: TicketDetail,
})

const subscribeHydration = () => () => {}

function TicketDetail() {
  const { ticket: initialTicket, restricted } = Route.useLoaderData()
  const { community, id } = Route.useParams()
  const { accountScope } = useAccount()
  const hydrated = useSyncExternalStore(
    subscribeHydration,
    () => true,
    () => false,
  )
  const current = useQuery({
    ...communityQueries.ticket(community, Number(id), accountScope ?? undefined),
    enabled: !!initialTicket,
  })
  const ticket = hydrated ? current.data : initialTicket
  const stats = ticket?.feedbackSummary
  const { slug } = useCommunity()
  const { t } = useTrans()
  const [mentionsOpen, setMentionsOpen] = useState(false)

  useEffect(() => {
    setMentionsOpen(false)
  }, [slug, ticket?.innerId])

  if (current.isError) throw current.error
  if (restricted) return <RestrictedResource node={restricted} />
  if (hydrated && (current.isPending || current.isPaused || current.isFetching)) return null
  if (!ticket || !stats) throw notFound()
  const statusLabel = STATUS_LABEL[ticket.status as keyof typeof STATUS_LABEL]

  return (
    <article className='mx-auto w-full max-w-3xl px-5 py-10'>
      <div className='mb-4 flex items-center gap-3 text-sm'>
        <span className='text-digest font-mono'>#{ticket.innerId}</span>
        <span className='bg-hoverBg rounded px-2 py-1'>
          {statusLabel ? t(statusLabel) : ticket.status}
        </span>
      </div>
      <h1 className='text-3xl font-semibold'>{ticket.title}</h1>
      <PostSubscription thread='TICKET' innerId={Number(id)} />
      {ticket.digest && <p className='text-digest mt-4 text-lg'>{ticket.digest}</p>}
      <div className='mt-4'>
        <Summary summary={stats} retry={() => void current.refetch()} />
      </div>
      <section className='border-divider mt-6 border-t pt-4'>
        <h2 className='text-sm font-medium'>{t('ticket.public.plan')}</h2>
        <p className='text-digest mt-1 text-sm'>
          {ticket.plannedStartAt && ticket.plannedEndAt
            ? `${ticket.plannedStartAt.slice(0, 10)} – ${ticket.plannedEndAt.slice(0, 10)}`
            : t('ticket.public.unscheduled')}
        </p>
      </section>
      {ticket.plainText && (
        <div className='mt-8 leading-7 whitespace-pre-wrap'>{ticket.plainText}</div>
      )}
      {ticket.sources.length > 0 && (
        <section className='border-divider mt-10 border-t pt-5'>
          <h2 className='mb-3 text-sm font-medium'>
            {t('ticket.original_sources', { count: stats.sourceCount })}
          </h2>
          <ul className='space-y-2'>
            {ticket.sources.map((source) => {
              if (!source.parentThread || !source.parentNumber) return null
              const href = ticketSourceHref(slug, {
                parentThread: source.parentThread,
                parentNumber: source.parentNumber,
                parentSlug: source.parentSlug,
                commentNumber: source.commentNumber,
              })
              return (
                <li key={source.id}>
                  <Link href={href} className='text-accent hover:underline' navigation='router'>
                    {source.title || `#${source.parentNumber}`}
                    {source.commentNumber && ` · #${source.commentNumber}`}
                  </Link>
                </li>
              )
            })}
          </ul>
        </section>
      )}
      <section className='border-divider mt-10 border-t pt-5'>
        <h2 className='mb-3 text-sm font-medium'>{t('ticket.public.updates')}</h2>
        {ticket.updates.filter((update) => update.visibility === 'PUBLIC').length > 0 ? (
          <ol className='space-y-4'>
            {ticket.updates
              .filter((update) => update.visibility === 'PUBLIC')
              .map((update) => (
                <li key={update.id} className='border-divider border-l-2 pl-3'>
                  {update.publishedAt && (
                    <time className='text-digest text-xs' dateTime={update.publishedAt}>
                      {update.publishedAt.slice(0, 10)}
                    </time>
                  )}
                  <p className='mt-1 text-sm leading-6 whitespace-pre-wrap'>{update.body}</p>
                </li>
              ))}
          </ol>
        ) : (
          <p className='text-digest text-sm'>{t('ticket.public.no_updates')}</p>
        )}
      </section>
      <button
        type='button'
        className='text-accent mt-6 text-sm hover:underline'
        aria-expanded={mentionsOpen}
        onClick={() => setMentionsOpen((open) => !open)}
      >
        {t('mentions_graph.title')}
      </button>
      {mentionsOpen && (
        <div className='mt-4'>
          <MentionsGraph
            community={slug}
            focus={{ type: 'TICKET', articleInnerId: String(ticket.innerId) }}
          />
        </div>
      )}
    </article>
  )
}
