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
  const { t } = useTrans()

  if (gate.loading || gate.error || !gate.can(GATE_ACTION.MCP_INSIGHTS_READ)) return null

  return (
    <Link to='/mcp-insights' search={{ view: 'findings' }} className={className}>
      {t('mcp_insights.title')}
    </Link>
  )
}
