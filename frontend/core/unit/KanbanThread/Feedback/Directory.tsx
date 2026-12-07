import { useQuery } from '@tanstack/react-query'
import { useEffect, useState } from 'react'

import { GraphQLRequestError } from '~/graphql/client'
import type { FeedbackReason } from '~/graphql/generated/graphql'
import useTrans from '~/hooks/useTrans'
import { Link } from '~/platform'
import { Q } from '~/query'
import type { FeedbackScreen } from '~/query/ticketFeedback'
import { ticketSourceHref } from '~/query/ticketSourcePath'
import useAccount from '~/stores/account/hooks'

import ParticipationCount from './ParticipationCount'
import useSalon from './salon'

const reasons: readonly FeedbackReason[] = ['COMMENT', 'UPVOTE', 'EMOTION']

type Props = {
  community: string
  ticketNumber?: number
  label?: string
  screen: FeedbackScreen
  open: (next: FeedbackScreen, label?: string) => void
  filter: (reason?: FeedbackReason) => void
}

export default function Directory({ community, ticketNumber, screen, label, open, filter }: Props) {
  const s = useSalon()
  const { t } = useTrans()
  const [pages, setPages] = useState<string[]>([])
  const reason = screen.kind === 'participants' ? screen.reason : undefined
  const { accountScope } = useAccount()
  const query = useQuery(
    Q.ticket.feedbackDirectory(community, screen, accountScope, ticketNumber, pages.at(-1)),
  )
  useEffect(() => {
    if (
      pages.length &&
      query.error instanceof GraphQLRequestError &&
      query.error.errors.some(
        ({ extensions }) => String(extensions?.reasonCode ?? extensions?.code) === '4203',
      )
    ) {
      setPages([])
    }
  }, [pages.length, query.error])
  const reasonLabel = (value: FeedbackReason) => t(`ticket.feedback.${value}`)
  const page = query.isError ? undefined : query.data
  const next =
    page?.pageInfo?.__typename === 'CursorPageInfo' && page.pageInfo.hasNextPage
      ? page.pageInfo.endCursor
      : null
  const retry = () => {
    if (pages.length) setPages([])
    else void query.refetch()
  }
  return (
    <section aria-live='polite'>
      {label && page?.state === 'READY' && !!page.totalCount && (
        <h3 className={s.subtitle}>{label}</h3>
      )}
      {screen.kind === 'participants' && (
        <label className={s.nav}>
          {t('ticket.feedback.reason')}
          <select
            className={s.filter}
            value={reason ?? ''}
            onChange={(e) => {
              setPages([])
              filter(reasons.find((value) => value === e.target.value))
            }}
          >
            <option value=''>{t('ticket.feedback.all')}</option>
            {reasons.map((value) => (
              <option key={value} value={value}>
                {t(`ticket.feedback.${value}`)}
              </option>
            ))}
          </select>
        </label>
      )}
      {query.error instanceof GraphQLRequestError &&
      query.error.errors.some(
        ({ extensions }) => String(extensions?.reasonCode ?? extensions?.code) === '4616',
      ) ? (
        <p>{t('ticket.feedback.rosterDenied')}</p>
      ) : query.isError || page?.state === 'UNAVAILABLE' ? (
        <button type='button' className={s.button} onClick={retry}>
          {t('ticket.feedback.retry')}
        </button>
      ) : !page || page.state === 'PENDING' ? (
        <p>{t('ticket.feedback.pending')}</p>
      ) : (
        <>
          {screen.kind === 'sources' && page.scopeParticipation && (
            <div className={s.stats}>
              {t('ticket.card.source', { count: page.totalCount ?? '—' })}
              <ParticipationCount summary={page.scopeParticipation} retry={retry} />
            </div>
          )}
          {page.entries?.length === 0 && <p>{t('ticket.feedback.empty')}</p>}
          {screen.kind === 'participants' && page.totalCount !== null && (
            <p className={s.stats}>
              {t(page.totalCount === 1 ? 'ticket.feedback.person' : 'ticket.feedback.people', {
                count: page.totalCount ?? '—',
              })}
            </p>
          )}
          {page.entries?.map((row) => {
            if ('sourceRef' in row) {
              const source = { sourceType: row.sourceType, sourceRef: row.sourceRef }
              return (
                <div className={s.row} key={row.sourceType + ':' + row.sourceRef}>
                  <Link
                    className={s.link}
                    href={ticketSourceHref(community, row)}
                    navigation='router'
                  >
                    {row.title}
                  </Link>
                  <div className={s.stats}>
                    {t('ticket.stats.upvotes', { count: row.upvotesCount ?? '—' })}
                    <span>{t('ticket.stats.comments', { count: row.commentsCount ?? '—' })}</span>
                    <span>{t('ticket.stats.views', { count: row.views ?? '—' })}</span>
                    <ParticipationCount
                      summary={row.participation}
                      retry={retry}
                      open={
                        accountScope && row.canReadParticipants
                          ? () => open({ kind: 'participants', source }, row.title)
                          : undefined
                      }
                    />
                  </div>
                  {row.reasons?.length ? (
                    <span className={s.stats}>{row.reasons.map(reasonLabel).join(' · ')}</span>
                  ) : null}
                  {ticketNumber === undefined && screen.kind === 'sources' && (
                    <button
                      type='button'
                      className={s.button}
                      onClick={() => open({ kind: 'tickets', source }, row.title)}
                    >
                      {t('ticket.feedback.tickets')}
                    </button>
                  )}
                </div>
              )
            }
            if ('userRef' in row) {
              return (
                <div className={s.row} key={row.userRef}>
                  <span>{row.nickname || row.login}</span>
                  <span className={s.stats}>{row.reasons.map(reasonLabel).join(' · ')}</span>
                </div>
              )
            }
            return (
              <div className={s.row} key={row.innerId}>
                <Link
                  className={s.link}
                  href={`/${community}/ticket/${row.innerId}`}
                  navigation='router'
                >
                  #{row.innerId} {row.title}
                </Link>
              </div>
            )
          })}
          <div className={s.nav}>
            {pages.length > 0 && (
              <button
                type='button'
                className={s.button}
                onClick={() => setPages(pages.slice(0, -1))}
              >
                {t('ticket.feedback.previous')}
              </button>
            )}
            {next && (
              <button type='button' className={s.button} onClick={() => setPages([...pages, next])}>
                {t('ticket.feedback.next')}
              </button>
            )}
          </div>
        </>
      )}
    </section>
  )
}
