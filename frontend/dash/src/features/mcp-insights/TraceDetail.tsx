import { useQuery } from '@tanstack/react-query'
import { Link } from '@tanstack/react-router'

import { browserGraphQLRequest } from '~/graphql/client'
import useTrans from '~/hooks/useTrans'
import useAccount from '~/stores/account/hooks'

import { utcTime } from './format'
import { mcpTrace } from './queries'
import useSalon from './salon'
import { type InsightSearch, traceFilter } from './search'

export default function TraceDetail({ callId, search }: { callId: string; search: InsightSearch }) {
  const s = useSalon()
  const { t, locale } = useTrans()
  const { accountScope } = useAccount()
  const filter = traceFilter(search)
  const trace = useQuery({
    queryKey: ['platform-mcp-trace', accountScope, callId, filter],
    queryFn: () =>
      browserGraphQLRequest(
        mcpTrace,
        { callId, filter },
        { accountScope: accountScope ?? undefined },
      ),
    enabled: !!accountScope,
  })
  const entry = trace.data?.mcpCall

  const facts = entry
    ? ([
        { label: t('mcp_insights.call_id'), value: entry.callId },
        { label: t('mcp_insights.request_id'), value: entry.requestId },
        { label: t('mcp_insights.occurred'), value: utcTime(entry.occurredAt, locale) },
        { label: t('mcp_insights.received'), value: utcTime(entry.insertedAt, locale) },
        { label: t('mcp_insights.duration'), value: `${entry.durationMs} ms` },
        { label: t('mcp_insights.result'), value: entry.result },
        { label: t('mcp_insights.stage'), value: entry.failureStage },
        { label: t('mcp_insights.field'), value: entry.failureField },
        { label: t('mcp_insights.error_code'), value: entry.errorCode },
        { label: t('mcp_insights.upstream'), value: entry.upstreamResult },
        { label: t('mcp_insights.login'), value: entry.login },
        { label: t('mcp_insights.community'), value: entry.communitySlug },
        {
          label: t('mcp_insights.client'),
          value: [entry.client, entry.clientVersion].filter(Boolean).join(' '),
        },
        { label: t('mcp_insights.transport'), value: entry.transport },
        { label: t('mcp_insights.reported_intent'), value: entry.intent },
        { label: t('mcp_insights.worker_release'), value: entry.mcpRelease },
        { label: t('mcp_insights.api_release'), value: entry.apiRelease },
      ] as const)
    : []

  return (
    <section className={s.section}>
      <Link to='/mcp-insights' search={{ ...search, callId: undefined }} className={s.link}>
        {t('mcp_insights.back_traces')}
      </Link>
      {trace.isPending && <p className={s.text}>{t('mcp_insights.loading')}</p>}
      {trace.isError && (
        <p role='alert' className={s.error}>
          {t('mcp_insights.load_error')}{' '}
          <button type='button' onClick={() => void trace.refetch()} className={s.link}>
            {t('mcp_insights.retry')}
          </button>
        </p>
      )}
      {trace.isSuccess && !entry && <p className={s.text}>{t('mcp_insights.missing_trace')}</p>}
      {entry && (
        <>
          <h2 className={s.title}>{entry.tool}</h2>
          <dl className={s.facts}>
            {facts.map(({ label, value }) => (
              <div className={s.fact} key={label}>
                <dt className={s.labelMuted}>{label}</dt>
                <dd>{value || t('mcp_insights.unknown')}</dd>
              </div>
            ))}
          </dl>
          {entry.summary && (
            <section>
              <h3 className={s.title}>{t('mcp_insights.summary')}</h3>
              <pre className='border-divider mt-2 overflow-x-auto rounded-lg border p-4 text-xs'>
                {JSON.stringify(
                  Object.fromEntries(
                    Object.entries(entry.summary).filter(
                      ([key, value]) => key !== '__typename' && value !== null,
                    ),
                  ),
                  null,
                  2,
                )}
              </pre>
            </section>
          )}
        </>
      )}
    </section>
  )
}
