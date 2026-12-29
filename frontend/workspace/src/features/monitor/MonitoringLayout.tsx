import { GATE_ACTION, type TGateAction } from '@groupher/contracts/gate'
import { type ReactNode } from 'react'

import useGate from '~/hooks/useGate'
import useTrans from '~/hooks/useTrans'
import { Link } from '~/platform'
import useCommunity from '~/stores/community/hooks'
import Portal from '~/unit/DsbThread/Portal'

import useSalon from './salon/layout'

const titles = {
  overview: 'monitor.overview',
  logs: 'monitor.logs',
  mcp: 'monitor.mcp',
  api: 'monitor.api',
} as const

export default function MonitoringLayout({
  community,
  source,
  action,
  children,
}: {
  community: string
  source: keyof typeof titles
  action?: TGateAction
  children: ReactNode
}) {
  const s = useSalon()
  const { t, locale } = useTrans()
  const { ref } = useCommunity()
  const gate = useGate({ community: { slug: community, ref: ref ?? '' } })
  const allowed = !action || gate.can(action, { scope: 'community', community })
  return (
    <div className={s.wrapper}>
      <nav className={s.mobileNav} aria-label={t('monitor.title')}>
        {(['overview', 'logs', 'mcp', 'api'] as const)
          .filter(
            (key) =>
              key === 'overview' ||
              gate.can(
                {
                  logs: GATE_ACTION.LOGGER_READ,
                  mcp: GATE_ACTION.MCP_COMMUNITY_READ,
                  api: GATE_ACTION.API_MONITOR_READ,
                }[key],
                { scope: 'community', community },
              ),
          )
          .map((key) => (
            <Link
              key={key}
              navigation='router'
              href={`/${community}/monitoring${key === 'overview' ? '' : `/${key}`}?lang=${locale}`}
              aria-current={key === source ? 'page' : undefined}
              className={key === source ? s.active : s.link}
            >
              {t(titles[key])}
            </Link>
          ))}
      </nav>
      <Portal
        title={t(titles[source])}
        desc={t('monitor.description')}
        withDivider={false}
        crumbItems={[
          { title: 'monitor.title', path: `/${community}/monitoring?lang=${locale}` },
          {
            title: titles[source],
            path: `/${community}/monitoring/${source === 'overview' ? '' : source}?lang=${locale}`,
          },
        ]}
      />
      {gate.loading ? (
        <p className={s.status}>{t('logger.loadingPermissions')}</p>
      ) : gate.error ? (
        <p className={s.status}>{t('logger.permissionError')}</p>
      ) : !allowed ? (
        <p className={s.status}>{t('monitor.sourceDenied')}</p>
      ) : (
        children
      )}
    </div>
  )
}
