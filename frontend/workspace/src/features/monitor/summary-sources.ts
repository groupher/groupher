import type { ResultOf } from '@graphql-typed-document-node/core'

import { browserGraphQLRequest } from '~/graphql/client'
import type { TTransKey } from '~/spec'
import { localDay } from '~/unit/MonitorGroups/periods'

import {
  communityApiSummary,
  communityLogsSummary,
  communityMcpSummary,
  monitorSourceSummaryFields,
  platformApiSummary,
  platformLogsSummary,
  platformMcpSummary,
} from './queries'

export type TSourceSummary = ResultOf<typeof monitorSourceSummaryFields>
export type TSummarySource = {
  key: string
  label: TTransKey
  recordLabel: TTransKey
  href: string
  recordsHref: (summary: TSourceSummary) => string
  load: (
    from: string,
    until: string,
    context: { accountScope: string },
  ) => Promise<TSourceSummary | null>
  notes?: (summary: TSourceSummary, t: (key: TTransKey) => string, locale: string) => string[]
  metrics: (
    summary: TSourceSummary,
    t: (key: TTransKey) => string,
    locale: string,
  ) => { label: string; value: string }[]
}

const baseMetric = (summary: TSourceSummary, label: string, locale: string) => ({
  label,
  value: Intl.NumberFormat(locale).format(summary.runtime.total),
})
const p95 = (summary: TSourceSummary, label: string, locale: string) => ({
  label,
  value:
    summary.runtime.p95DurationMs == null
      ? '—'
      : `${Intl.NumberFormat(locale).format(summary.runtime.p95DurationMs)} ms`,
})

/** 分别构造 Logs、MCP 和 API 摘要请求，不合并鉴权与失败状态。 */
export function summarySources(community?: string, locale = 'en'): TSummarySource[] {
  const href = (key: string) =>
    community
      ? `/${community}/monitoring/${key}?lang=${locale}`
      : `/mcp-insights?view=${key === 'mcp' ? 'findings' : key}&lang=${locale}`
  const recordsHref = (key: string, summary: TSourceSummary) => {
    const day = localDay(new Date(summary.runtime.windowStart))
    if (community) {
      const query = new URLSearchParams({
        view: 'records',
        day,
        anchor: summary.runtime.visibleUntil,
      })
      if (key === 'api') query.set('recordType', 'REQUESTS')
      return `${href(key)}&${query}`
    }
    if (key === 'mcp') {
      const query = new URLSearchParams({
        view: 'traces',
        lang: locale,
        traceDay: day,
        windowStart: summary.runtime.windowStart,
        windowEnd: summary.runtime.windowEnd,
        visibleUntil: summary.runtime.visibleUntil,
      })
      return `/mcp-insights?${query}`
    }
    const observation = {
      view: 'records',
      day,
      anchor: summary.runtime.visibleUntil,
      ...(key === 'api' ? { recordType: 'REQUESTS' } : {}),
    }
    return `${href(key)}&observation=${encodeURIComponent(JSON.stringify(observation))}`
  }
  return [
    {
      key: 'logs',
      label: 'monitor.logs',
      recordLabel: 'logger.events',
      href: href('logs'),
      recordsHref: (summary) => recordsHref('logs', summary),
      load: async (from, until, context) =>
        community
          ? (await browserGraphQLRequest(communityLogsSummary, { community, from, until }, context))
              .communityLogsSummary
          : (await browserGraphQLRequest(platformLogsSummary, { from, until }, context))
              .platformLogsSummary,
      metrics: (summary, t, locale) => [
        baseMetric(summary, t('logger.events'), locale),
        ...(['info', 'warning', 'error'] as const).map((level) => ({
          label: t(`logger.${level}`),
          value:
            summary.runtime[level] == null
              ? '—'
              : Intl.NumberFormat(locale).format(summary.runtime[level]),
        })),
      ],
    },
    {
      key: 'mcp',
      label: 'monitor.mcp',
      recordLabel: 'monitor.calls',
      href: href('mcp'),
      recordsHref: (summary) => recordsHref('mcp', summary),
      load: async (from, until, context) =>
        community
          ? (await browserGraphQLRequest(communityMcpSummary, { community, from, until }, context))
              .communityMcpSummary
          : (await browserGraphQLRequest(platformMcpSummary, { from, until }, context))
              .platformMcpSummary,
      notes: (summary, t, locale) => [
        `${t('monitor.metricSamples')} · ${summary.runtime.successSamples == null ? t('monitor.unknown') : Intl.NumberFormat(locale).format(summary.runtime.successSamples)} · ${t('monitor.unknown')} ${summary.runtime.unknown == null ? '—' : Intl.NumberFormat(locale).format(summary.runtime.unknown)}`,
      ],
      metrics: (summary, t, locale) => [
        baseMetric(summary, t('mcp_insights.occurrences'), locale),
        {
          label: t('monitor.successRate'),
          value:
            summary.runtime.successRatioPpm != null &&
            summary.runtime.successSamples != null &&
            summary.runtime.successSamples > 0
              ? Intl.NumberFormat(locale, { style: 'percent', maximumFractionDigits: 2 }).format(
                  summary.runtime.successRatioPpm / 1_000_000,
                )
              : '—',
        },
        p95(summary, t('monitor.p95'), locale),
      ],
    },
    {
      key: 'api',
      label: 'monitor.api',
      recordLabel: 'monitor.apiRequests',
      href: href('api'),
      recordsHref: (summary) => recordsHref('api', summary),
      load: async (from, until, context) =>
        community
          ? (await browserGraphQLRequest(communityApiSummary, { community, from, until }, context))
              .communityApiSummary
          : (await browserGraphQLRequest(platformApiSummary, { from, until }, context))
              .platformApiSummary,
      metrics: (summary, t, locale) => {
        const metric = summary.runtime.executionFailureRate
        return [
          baseMetric(summary, t('monitor.apiRequests'), locale),
          {
            label: t('monitor.executionFailureRate'),
            value:
              metric?.state === 'AVAILABLE' && metric.ratioPpm != null
                ? Intl.NumberFormat(locale, { style: 'percent', maximumFractionDigits: 2 }).format(
                    metric.ratioPpm / 1_000_000,
                  )
                : '—',
          },
          p95(summary, t('monitor.p95'), locale),
        ]
      },
    },
  ]
}
