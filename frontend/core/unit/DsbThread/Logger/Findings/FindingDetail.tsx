import { useQuery } from '@tanstack/react-query'

import { browserGraphQLRequest } from '~/graphql/client'
import useTrans from '~/hooks/useTrans'
import { communityFinding, communityFindingEvidence } from '~/schemas/pages/logger'
import useAccount from '~/stores/account/hooks'
import { categoryLabel, severityLabel, suggestionLabel } from '~/unit/ObserverGroups/finding'
import FindingImpact from '~/unit/ObserverGroups/FindingImpact'

import Detail from '../Detail'
import FilterInput from '../FilterInput'
import useSalon from './salon'
import type { TFindingsProps } from './spec'

type TProps = TFindingsProps & { community: string; id: string; canFilterUser: boolean }

export default function FindingDetail({ community, id, canFilterUser, search, onSearch }: TProps) {
  const s = useSalon()
  const { t } = useTrans()
  const { accountScope } = useAccount()
  const deniedFilter = Boolean(search.evidenceLogin && !canFilterUser)
  const variables = { community, findingId: id }
  const detail = useQuery({
    queryKey: ['community-findings', 'detail', accountScope, variables],
    queryFn: () => {
      if (!accountScope) throw new Error('Account context required for findings')
      return browserGraphQLRequest(communityFinding, variables, { accountScope })
    },
    enabled: !!accountScope,
  })
  const finding = detail.data?.communityFinding
  const evidenceFilter = { login: search.evidenceLogin, ticketId: search.evidenceTicket }
  const evidenceVariables = { ...variables, filter: evidenceFilter, cursor: search.evidenceCursor }
  const evidence = useQuery({
    queryKey: [
      'community-findings',
      'evidence',
      accountScope,
      evidenceVariables,
      finding?.snapshotToken,
    ],
    queryFn: () => {
      if (!accountScope || !finding?.snapshotToken) throw new Error('Finding snapshot required')
      return browserGraphQLRequest(
        communityFindingEvidence,
        { ...evidenceVariables, snapshotToken: finding.snapshotToken },
        { accountScope },
      )
    },
    enabled: !!accountScope && !deniedFilter && !!finding?.snapshotToken,
  })
  const page = evidence.data?.communityFindingEvidence
  const metrics = (finding?.metrics ?? {}) as Record<string, number>
  const metricLabels = {
    commands: t('logger.findingCommands'),
    tickets: t('logger.findingTickets'),
    pending_changes: t('logger.findingPendingChanges'),
    failed_attempts: t('logger.findingFailedAttempts'),
    unknown_impact_attempts: t('logger.findingUnknownImpact'),
  }

  return (
    <section className={s.section}>
      <button
        type='button'
        className='self-start'
        onClick={() => onSearch({ findingId: undefined, evidenceCursor: undefined })}
      >
        {t('logger.findingBack')}
      </button>
      {detail.isError ? (
        <button type='button' onClick={() => void detail.refetch()}>
          {t('logger.detailError')}
        </button>
      ) : detail.isPending ? (
        <p>{t('logger.loadingDetail')}</p>
      ) : !finding ? (
        <p>{t('logger.invisible')}</p>
      ) : (
        <div className='grid gap-6 lg:grid-cols-2'>
          <div>
            <h1 className={s.heading}>{finding.title}</h1>
            <p className={s.muted}>
              {t(categoryLabel[finding.category])} · {t(severityLabel[finding.severity])} ·{' '}
              <FindingImpact impact={finding.impact} />
            </p>
            <p className={s.muted}>
              {t('logger.findingWindow')} · {finding.windowFrom} – {finding.windowUntil}
            </p>
            <p className={s.muted}>
              {t('observer.trigger')} · {finding.reason}
            </p>
            {suggestionLabel[finding.category] && (
              <p className={s.muted}>
                {t('observer.suggestion')} · {t(suggestionLabel[finding.category]!)}
              </p>
            )}
            <dl className={s.controls}>
              {Object.entries(metricLabels).map(
                ([key, label]) =>
                  Number.isFinite(metrics[key]) && (
                    <div key={key}>
                      <dt className={s.muted}>{label}</dt>
                      <dd>{metrics[key]}</dd>
                    </div>
                  ),
              )}
            </dl>
          </div>
          <div className='min-w-0 space-y-3'>
            <h2 className='text-base font-semibold'>{t('logger.findingEvidence')}</h2>
            <div className={s.controls}>
              <label>
                {t('logger.user')}{' '}
                <FilterInput
                  value={search.evidenceLogin ?? ''}
                  onCommit={(evidenceLogin) =>
                    onSearch({ evidenceLogin, evidenceCursor: undefined })
                  }
                  disabled={!canFilterUser}
                />
              </label>
              <label>
                {t('logger.ticket')}{' '}
                <FilterInput
                  uuid
                  value={search.evidenceTicket ?? ''}
                  onCommit={(evidenceTicket) =>
                    onSearch({ evidenceTicket, evidenceCursor: undefined })
                  }
                />
              </label>
            </div>
            {deniedFilter ? (
              <div>
                <p>{t('logger.userDenied')}</p>
                <button
                  type='button'
                  onClick={() => onSearch({ evidenceLogin: undefined, evidenceCursor: undefined })}
                >
                  {t('logger.clearUser')}
                </button>
              </div>
            ) : evidence.isError ? (
              <button
                type='button'
                onClick={async () => {
                  const next = await detail.refetch()
                  if (search.evidenceCursor) onSearch({ evidenceCursor: undefined })
                  else if (next.data?.communityFinding?.snapshotToken === finding.snapshotToken) {
                    await evidence.refetch()
                  }
                }}
              >
                {t('logger.queryError')}
              </button>
            ) : evidence.isPending ? (
              <p>{t('logger.loadingDetail')}</p>
            ) : (
              <div>
                {page?.evidenceExpired && (
                  <p className={s.muted}>{t('logger.findingEvidenceExpired')}</p>
                )}
                {!page?.entries.length && <p>{t('logger.empty')}</p>}
                {page?.entries.map((event) => (
                  <article className={s.evidence} key={event.eventId}>
                    <time className={s.muted} dateTime={event.occurredAt}>
                      {event.occurredAt}
                    </time>
                    {event.detectedStatus && (
                      <p className={s.muted}>
                        {t('logger.findingDetectedStatus')} {event.detectedStatus}
                        {event.currentStatus && (
                          <>
                            {' '}
                            · {t('logger.findingCurrentStatus')} {event.currentStatus}
                          </>
                        )}
                      </p>
                    )}
                    <Detail
                      title={event.event}
                      community={community}
                      eventId={event.eventId}
                      filter={{
                        ...evidenceFilter,
                        after: finding.windowFrom,
                        before: finding.windowUntil,
                        ingestedBefore: finding.ingestedBefore,
                      }}
                    />
                  </article>
                ))}
                {(search.evidenceCursor || page?.hasNextPage) && (
                  <div className={s.controls}>
                    <button
                      type='button'
                      disabled={!search.evidenceCursor}
                      onClick={() => onSearch({ evidenceCursor: undefined })}
                    >
                      {t('logger.first')}
                    </button>
                    <button
                      type='button'
                      disabled={!page?.hasNextPage}
                      onClick={() => onSearch({ evidenceCursor: page?.endCursor ?? undefined })}
                    >
                      {t('logger.next')}
                    </button>
                  </div>
                )}
              </div>
            )}
          </div>
        </div>
      )}
    </section>
  )
}
