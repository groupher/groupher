import { skipToken, useQuery } from '@tanstack/react-query'
import { Link } from '@tanstack/react-router'
import { type SubmitEvent, useEffect, useRef, useState } from 'react'

import { browserGraphQLRequest, GraphQLRequestError } from '~/graphql/client'
import useTrans from '~/hooks/useTrans'
import useAccount from '~/stores/account/hooks'
import { categoryLabel, severityLabel, suggestionLabel } from '~/unit/MonitorGroups/finding'
import FindingImpact from '~/unit/MonitorGroups/FindingImpact'

import { findingTitle } from '../monitor/finding-title'
import FindingComparison from './FindingComparison'
import FindingProductLink from './FindingProductLink'
import FindingProductLinks from './FindingProductLinks'
import FindingRegression from './FindingRegression'
import FindingStatusForm from './FindingStatusForm'
import { metric, ratio, utcTime } from './format'
import { mcpEvidence, mcpFinding } from './queries'
import useSalon from './salon'
import {
  type ChangeSearch,
  type InsightSearch,
  traceFromFinding,
  validateInsightSearch,
} from './search'

export default function FindingDetail({
  findingId,
  search,
  changeSearch,
  canManage,
}: {
  findingId: string
  search: InsightSearch
  changeSearch: ChangeSearch
  canManage: boolean
}) {
  const s = useSalon()
  const { t, locale } = useTrans()
  const { accountScope } = useAccount()
  const detail = useQuery({
    queryKey: ['platform-mcp-finding', accountScope, findingId],
    queryFn: () =>
      browserGraphQLRequest(mcpFinding, { findingId }, { accountScope: accountScope ?? undefined }),
    enabled: !!accountScope,
  })
  const finding = detail.data?.mcpFinding
  const recurrence = finding?.recurrenceRelease
  const review = search.reviewEvidence && !!recurrence
  const history = !review && search.historyEvidence && finding?.status !== 'OPEN'
  const snapshotToken = finding?.snapshotToken
  const filter = {
    login: search.evidenceLogin,
    communitySlug: search.evidenceCommunity,
    requestId: search.evidenceRequestId,
  }
  const samples = useQuery({
    queryKey: [
      'platform-mcp-finding-evidence',
      accountScope,
      findingId,
      snapshotToken,
      review,
      history,
      filter,
      search.evidenceCursor,
    ],
    queryFn: snapshotToken
      ? () =>
          browserGraphQLRequest(
            mcpEvidence,
            {
              findingId,
              snapshotToken,
              filter,
              review,
              history,
              first: 20,
              after: search.evidenceCursor,
            },
            { accountScope: accountScope ?? undefined },
          )
      : skipToken,
    enabled: !!accountScope && !!snapshotToken && !detail.isFetching,
  })
  const evidence = samples.isSuccess ? samples.data.mcpFindingEvidence : undefined
  const [replacement, setReplacement] = useState<{ id: string; token: string }>()
  const recovery = useRef<string | null>(null)
  const stale =
    samples.error instanceof GraphQLRequestError &&
    samples.error.errors.some(
      ({ extensions }) =>
        extensions?.code === 'finding_snapshot_stale' ||
        extensions?.code === 'invalid_finding_cursor',
    )
  const { refetch: refreshFinding } = detail

  // 检测可能在两个请求之间完成。连续失效时保留手动重试，避免自动刷新循环。
  useEffect(() => {
    if (samples.isSuccess) recovery.current = null
    if (!stale || recovery.current === findingId) return

    recovery.current = findingId
    if (search.evidenceCursor) changeSearch({ evidenceCursor: undefined }, true)
    void refreshFinding().then(({ data }) => {
      const nextToken = data?.mcpFinding?.snapshotToken
      if (nextToken && nextToken !== snapshotToken)
        setReplacement({ id: findingId, token: nextToken })
    })
  }, [
    snapshotToken,
    stale,
    samples.isSuccess,
    findingId,
    search.evidenceCursor,
    changeSearch,
    refreshFinding,
  ])

  function traceSearch(callId?: string) {
    if (!finding || !evidence) return search

    return {
      ...search,
      ...traceFromFinding(finding, search, callId),
      windowStart: evidence.windowStart,
      windowEnd: evidence.windowEnd,
      visibleUntil: evidence.visibleUntil,
      mcpRelease: evidence.mcpRelease ?? undefined,
    }
  }

  function submit(event: SubmitEvent<HTMLFormElement>) {
    event.preventDefault()
    const validated = validateInsightSearch(Object.fromEntries(new FormData(event.currentTarget)))
    changeSearch({
      evidenceLogin: validated.evidenceLogin,
      evidenceCommunity: validated.evidenceCommunity,
      evidenceRequestId: validated.evidenceRequestId,
      evidenceCursor: undefined,
    })
  }

  return (
    <section className={s.section}>
      <Link
        to='/mcp-insights'
        search={{
          ...search,
          findingId: undefined,
          evidenceCursor: undefined,
          historyEvidence: undefined,
          reviewEvidence: undefined,
        }}
        className={s.link}
      >
        {t('mcp_insights.back_findings')}
      </Link>
      {detail.isPending && <p className={s.text}>{t('mcp_insights.loading')}</p>}
      {detail.isError && (
        <p role='alert' className={s.error}>
          {t('mcp_insights.load_error')}{' '}
          <button type='button' className={s.link} onClick={() => void detail.refetch()}>
            {t('mcp_insights.retry')}
          </button>
        </p>
      )}
      {detail.isSuccess && !finding && (
        <p className={s.text}>{t('mcp_insights.missing_finding')}</p>
      )}
      {finding && (
        <>
          <div className='grid gap-6 lg:grid-cols-2'>
            <div className='space-y-4'>
              <header className='space-y-1'>
                <h2 className={s.title}>{findingTitle(finding, t)}</h2>
                <p className={s.text}>
                  {finding.category && t(categoryLabel[finding.category])}
                  {finding.severity && ` · ${t(severityLabel[finding.severity])}`}
                  {` · ${t(`mcp_insights.status_${finding.status}`)}`}
                  {!finding.active && ` · ${t('mcp_insights.inactive')}`}
                </p>
              </header>
              <p className={s.text}>
                {t('monitor.trigger')} · {finding.reason}
              </p>
              {finding.category && suggestionLabel[finding.category] && (
                <p className={s.text}>
                  {t('monitor.suggestion')} · {t(suggestionLabel[finding.category]!)}
                </p>
              )}
              {canManage &&
                (finding.status === 'OPEN' ||
                  (review && !!evidence?.entries.length && !evidence.evidenceExpired)) && (
                  <FindingStatusForm
                    findingId={findingId}
                    status={finding.status}
                    version={finding.statusVersion}
                    recurrenceRelease={review ? finding.recurrenceRelease : undefined}
                  />
                )}
              <dl className={s.facts}>
                <div>
                  <dt className={s.labelMuted}>{t('mcp_insights.occurrences')}</dt>
                  <dd>
                    {finding.impact ? (
                      <FindingImpact impact={finding.impact} />
                    ) : (
                      finding.occurrences
                    )}{' '}
                    · {ratio(finding.ratioPpm, locale)}
                  </dd>
                </div>
                {(
                  [
                    ['affected_users', 'affected_users'],
                    ['affected_communities', 'affected_communities'],
                    ['unknown_users', 'unidentified'],
                  ] as const
                ).map(([metricKey, label]) => {
                  const value = metric(finding.metrics, metricKey)
                  return value == null ? null : (
                    <div key={metricKey}>
                      <dt className={s.labelMuted}>{t(`mcp_insights.${label}`)}</dt>
                      <dd>{value}</dd>
                    </div>
                  )
                })}
                <div>
                  <dt className={s.labelMuted}>{t('mcp_insights.first_seen')}</dt>
                  <dd>{utcTime(finding.firstSeenAt, locale)} UTC</dd>
                </div>
                <div>
                  <dt className={s.labelMuted}>{t('mcp_insights.last_seen')}</dt>
                  <dd>{utcTime(finding.lastSeenAt, locale)} UTC</dd>
                </div>
                <div>
                  <dt className={s.labelMuted}>{t('mcp_insights.window')}</dt>
                  <dd>
                    {utcTime(finding.windowFrom, locale)} – {utcTime(finding.windowUntil, locale)}
                  </dd>
                </div>
                <div>
                  <dt className={s.labelMuted}>{t('mcp_insights.as_of')}</dt>
                  <dd>{utcTime(finding.ingestedBefore, locale)} UTC</dd>
                </div>
                {finding.dispositionAt && (
                  <div>
                    <dt className={s.labelMuted}>{t('mcp_insights.disposition_at')}</dt>
                    <dd>
                      {utcTime(finding.dispositionAt, locale)} UTC
                      {finding.dispositionRelease && ` · ${finding.dispositionRelease}`}
                    </dd>
                  </div>
                )}
                {finding.recurrenceAt && (
                  <div>
                    <dt className={s.labelMuted}>{t('mcp_insights.recurrence_at')}</dt>
                    <dd>
                      {utcTime(finding.recurrenceAt, locale)} UTC
                      {finding.recurrenceRelease && ` · ${finding.recurrenceRelease}`}
                    </dd>
                  </div>
                )}
              </dl>
            </div>
            <div className='min-w-0 space-y-3'>
              <header className='flex items-center justify-between gap-3'>
                <h3 className={s.title}>{t('mcp_insights.evidence')}</h3>
                {recurrence && (
                  <Link
                    to='/mcp-insights'
                    className={s.link}
                    search={{
                      ...search,
                      reviewEvidence: review ? undefined : true,
                      historyEvidence: undefined,
                      evidenceCursor: undefined,
                    }}
                  >
                    {t(review ? 'mcp_insights.original_evidence' : 'mcp_insights.review_evidence')}
                  </Link>
                )}
                {finding.status !== 'OPEN' && (
                  <Link
                    to='/mcp-insights'
                    className={s.link}
                    search={{
                      ...search,
                      historyEvidence: history ? undefined : true,
                      reviewEvidence: undefined,
                      evidenceCursor: undefined,
                    }}
                  >
                    {t(
                      history ? 'mcp_insights.original_evidence' : 'mcp_insights.history_evidence',
                    )}
                  </Link>
                )}
                {!history && evidence && !evidence.evidenceExpired && (
                  <Link to='/mcp-insights' search={traceSearch()} className={s.link}>
                    {t('mcp_insights.open_traces')}
                  </Link>
                )}
              </header>
              <form
                className={s.controls}
                onSubmit={submit}
                key={[findingId, filter.login, filter.communitySlug, filter.requestId].join(':')}
              >
                {(
                  [
                    ['evidenceLogin', 'login', filter.login],
                    ['evidenceCommunity', 'community', filter.communitySlug],
                    ['evidenceRequestId', 'request_id', filter.requestId],
                  ] as const
                ).map(([name, label, value]) => (
                  <label key={name} className={s.label}>
                    {t(`mcp_insights.${label}`)}
                    <input name={name} defaultValue={value} maxLength={128} className={s.input} />
                  </label>
                ))}
                <button type='submit' className={s.button}>
                  {t('mcp_insights.apply')}
                </button>
              </form>
              {samples.isPending && <p className={s.text}>{t('mcp_insights.loading')}</p>}
              {samples.isError && (
                <p role='alert' className={s.error}>
                  {t('mcp_insights.load_error')}{' '}
                  <button
                    type='button'
                    className={s.link}
                    onClick={() => {
                      if (stale) {
                        void refreshFinding()
                      } else {
                        void samples.refetch()
                      }
                    }}
                  >
                    {t('mcp_insights.retry')}
                  </button>
                </p>
              )}
              {replacement?.id === findingId &&
                replacement.token === snapshotToken &&
                samples.isSuccess &&
                !samples.isFetching && (
                  <p role='status' className={s.text}>
                    {t('monitor.evidenceSnapshotChanged')}
                  </p>
                )}
              {!history && evidence?.evidenceComplete === false && (
                <p className={s.text}>{t('monitor.evidenceIncomplete')}</p>
              )}
              {evidence?.evidenceExpired && (
                <p className={s.text}>{t('mcp_insights.evidence_expired')}</p>
              )}
              {evidence &&
                !history &&
                !evidence.evidenceExpired &&
                Date.parse((review && finding.recurrenceFrom) || finding.windowFrom) <
                  Date.parse(evidence.retainedAfter) && (
                  <p className={s.text}>{t('mcp_insights.evidence_partial')}</p>
                )}
              {evidence && !evidence.evidenceExpired && evidence.entries.length === 0 && (
                <p className={s.text}>{t('mcp_insights.empty_evidence')}</p>
              )}
              {evidence && evidence.entries.length > 0 && (
                <ul className={s.list}>
                  {evidence.entries.map((entry) => (
                    <li key={entry.callId}>
                      <Link
                        to='/mcp-insights'
                        search={traceSearch(entry.callId)}
                        className={s.listItem}
                      >
                        <span>
                          <strong>{entry.tool}</strong>
                          <span className={`mt-1 block ${s.text}`}>
                            {[entry.failureStage, entry.failureField, entry.errorCode]
                              .filter(Boolean)
                              .join(' · ')}
                          </span>
                        </span>
                        <time className={s.text} dateTime={entry.occurredAt}>
                          {utcTime(entry.occurredAt, locale)}
                        </time>
                      </Link>
                    </li>
                  ))}
                </ul>
              )}
              {(search.evidenceCursor || evidence?.hasNextPage) && (
                <div className='flex justify-end gap-3'>
                  <button
                    type='button'
                    className={s.button}
                    disabled={!search.evidenceCursor}
                    onClick={() => changeSearch({ evidenceCursor: undefined })}
                  >
                    {t('mcp_insights.first')}
                  </button>
                  <button
                    type='button'
                    className={s.button}
                    disabled={!evidence?.hasNextPage || !evidence.endCursor}
                    onClick={() =>
                      changeSearch({ evidenceCursor: evidence?.endCursor ?? undefined })
                    }
                  >
                    {t('mcp_insights.next')}
                  </button>
                </div>
              )}
              <FindingComparison
                findingId={findingId}
                finding={finding}
                search={search}
                changeSearch={changeSearch}
              />
              {evidence && !review && !history && (
                <FindingRegression finding={finding} entries={evidence.entries} />
              )}
              <FindingProductLinks entries={finding.productLinks ?? []} />
              {canManage && (
                <FindingProductLink
                  key={JSON.stringify([findingId, accountScope])}
                  findingId={findingId}
                />
              )}
            </div>
          </div>
        </>
      )}
    </section>
  )
}
