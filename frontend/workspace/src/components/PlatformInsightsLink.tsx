import { GATE_ACTION } from '@groupher/contracts/gate'
import { Link } from '@tanstack/react-router'

import useGate from '~/hooks/useGate'
import useTrans from '~/hooks/useTrans'

export default function PlatformInsightsLink({
  className = 'text-digest mt-4 block px-3 text-sm font-medium hover:underline',
}: {
  className?: string
}) {
  const gate = useGate()
  const { t, locale } = useTrans()

  if (gate.loading || gate.error) return null
  const canReadMcp = gate.can(GATE_ACTION.MCP_INSIGHTS_READ)
  const canReadLogs = gate.can(GATE_ACTION.LOGGER_PLATFORM_READ)
  const canReadApi = gate.can(GATE_ACTION.API_MONITOR_PLATFORM_READ)
  if (!canReadMcp && !canReadLogs && !canReadApi) return null
  const view = canReadMcp ? 'findings' : canReadLogs ? 'logs' : 'api'

  return (
    <Link
      to='/mcp-insights'
      search={{ view, lang: locale === 'zh' ? 'zh' : 'en' }}
      className={className}
    >
      {canReadMcp ? t('mcp_insights.title') : canReadLogs ? t('logger.logs') : 'API'}
    </Link>
  )
}
