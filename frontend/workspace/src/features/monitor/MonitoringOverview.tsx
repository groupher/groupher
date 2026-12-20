import { GATE_ACTION } from '@groupher/contracts/gate'
import { useEffect, useState } from 'react'

import useGate from '~/hooks/useGate'
import useTrans from '~/hooks/useTrans'
import Button from '~/ui/Buttons/Button'
import Input from '~/ui/Input'
import { localDayBoundary, validDay } from '~/unit/MonitorGroups/periods'

import useSalon from './salon/overview'
import SourceSummary from './SourceSummary'
import { summarySources } from './summary-sources'
import useMonitorClock from './useMonitorClock'

export default function MonitoringOverview({
  community,
  communityRef,
  day,
  onDay,
}: {
  community?: string
  communityRef?: string
  day?: string
  onDay: (day: string) => void
}) {
  const s = useSalon()
  const { t, locale } = useTrans()
  const gate = useGate(
    community ? { community: { slug: community, ref: communityRef ?? '' } } : undefined,
  )
  const clock = useMonitorClock()
  const current = day ?? clock.day
  const [draft, setDraft] = useState(current)
  useEffect(() => setDraft(current), [current])
  const actions = community
    ? {
        logs: GATE_ACTION.LOGGER_READ,
        mcp: GATE_ACTION.MCP_COMMUNITY_READ,
        api: GATE_ACTION.API_MONITOR_READ,
      }
    : {
        logs: GATE_ACTION.LOGGER_PLATFORM_READ,
        mcp: GATE_ACTION.MCP_INSIGHTS_READ,
        api: GATE_ACTION.API_MONITOR_PLATFORM_READ,
      }
  const context = community
    ? { scope: 'community' as const, community }
    : { scope: 'global' as const }
  const sources = summarySources(community, locale).filter((source) =>
    gate.can(actions[source.key as keyof typeof actions], context),
  )
  const apply = () => {
    const next = validDay(draft)
    if (next) onDay(next)
  }
  return (
    <div className={s.wrapper}>
      <div className={s.filters}>
        <label>
          {t('monitor.day')}
          <Input
            type='date'
            value={draft}
            width={s.inputWidth}
            className={s.input}
            onChange={(event) => setDraft(event.target.value)}
            onEnter={apply}
          />
        </label>
        <Button size='small' ghost onClick={apply}>
          {t('mcp_insights.apply')}
        </Button>
        <span className={s.note}>{Intl.DateTimeFormat().resolvedOptions().timeZone}</span>
      </div>
      {gate.loading ? (
        <p className={s.note}>{t('logger.loadingPermissions')}</p>
      ) : gate.error ? (
        <p className={s.note}>{t('logger.permissionError')}</p>
      ) : !sources.length ? (
        <p className={s.note}>{t('monitor.sourceDenied')}</p>
      ) : (
        sources.map((source) => (
          <SourceSummary
            key={`${community}:${source.key}`}
            source={source}
            from={localDayBoundary(current)}
            until={localDayBoundary(current, 1)}
            now={clock.now}
          />
        ))
      )}
    </div>
  )
}
