import { GATE_ACTION } from '@groupher/contracts/gate'
import { Link } from '@tanstack/react-router'
import ApiMonitoring from '@workspace/features/monitor/ApiMonitoring'
import SourceObservations from '@workspace/features/monitor/SourceObservations'
import { platformLogSource } from '@workspace/features/monitor/sources'

import useGate from '~/hooks/useGate'
import useTrans from '~/hooks/useTrans'

import Feedback from './Feedback'
import Findings from './Findings'
import Overview from './Overview'
import useSalon from './salon'
import { type ChangeSearch, type InsightSearch, insightViews } from './search'
import Tools from './Tools'
import Traces from './Traces'

export default function Insights({
  search,
  changeSearch,
}: {
  search: InsightSearch
  changeSearch: ChangeSearch
}) {
  const s = useSalon()
  const { t } = useTrans()
  const gate = useGate()
  const allowed = gate.can(GATE_ACTION.MCP_INSIGHTS_READ)
  const canManage = gate.can(GATE_ACTION.MCP_INSIGHTS_MANAGE)
  const canReadLogs = gate.can(GATE_ACTION.LOGGER_PLATFORM_READ)
  const canReadApi = gate.can(GATE_ACTION.API_MONITOR_PLATFORM_READ)
  const visible = insightViews.filter((item) =>
    item === 'logs' ? canReadLogs : item === 'api' ? canReadApi : allowed,
  )
  const requested = search.view ?? 'findings'
  const view = requested

  return (
    <main className={s.shell}>
      <header className='flex items-center justify-between gap-3'>
        <h1 className={s.heading}>
          {t(
            view === 'logs'
              ? 'monitor.logs'
              : view === 'api'
                ? 'monitor.api'
                : visible.length
                  ? 'mcp_insights.title'
                  : 'monitor.title',
          )}
        </h1>
        <Link className={s.link} to='/'>
          {t('mcp_insights.back_dashboard')}
        </Link>
      </header>
      {gate.loading ? (
        <p className={`mt-5 ${s.text}`}>{t('mcp_insights.loading')}</p>
      ) : gate.error ? (
        <p className={`mt-5 ${s.error}`} role='alert'>
          {t('mcp_insights.permission_error')}
        </p>
      ) : !visible.includes(view) ? (
        <p className={`mt-5 ${s.text}`}>
          {t(view === 'logs' || view === 'api' ? 'monitor.sourceDenied' : 'mcp_insights.denied')}
        </p>
      ) : (
        <>
          <nav className={s.tabs} aria-label={t('mcp_insights.title')}>
            {visible.map((item) => (
              <Link
                key={item}
                to='/mcp-insights'
                search={{
                  ...search,
                  view: item,
                  ...(item !== view &&
                  (item === 'logs' || item === 'api' || view === 'logs' || view === 'api')
                    ? { observation: undefined }
                    : {}),
                }}
                aria-current={view === item ? 'page' : undefined}
                className={view === item ? s.activeTab : s.text}
              >
                {item === 'api'
                  ? 'API'
                  : item === 'logs'
                    ? t('logger.logs')
                    : t(`mcp_insights.${item}`)}
              </Link>
            ))}
          </nav>
          {view === 'findings' && (
            <Findings search={search} changeSearch={changeSearch} canManage={canManage} />
          )}
          {view === 'overview' && <Overview search={search} changeSearch={changeSearch} />}
          {view === 'traces' && <Traces search={search} changeSearch={changeSearch} />}
          {view === 'tools' && <Tools search={search} />}
          {view === 'logs' && (
            <SourceObservations
              source={platformLogSource}
              search={search.observation}
              onSearch={(observation, replace) => changeSearch({ observation }, replace)}
            />
          )}
          {view === 'api' && (
            <ApiMonitoring
              search={search.observation}
              onSearch={(observation, replace) => changeSearch({ observation }, replace)}
            />
          )}
          {view === 'feedback' && <Feedback search={search} changeSearch={changeSearch} />}
        </>
      )}
    </main>
  )
}
