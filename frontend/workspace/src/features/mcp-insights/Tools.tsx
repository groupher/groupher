import { Link } from '@tanstack/react-router'

import useTrans from '~/hooks/useTrans'

import catalog from '../../../../../packages/contracts/mcp/tools.contract.json'
import useSalon from './salon'
import type { InsightSearch } from './search'

export default function Tools({ search }: { search: InsightSearch }) {
  const s = useSalon()
  const { t } = useTrans()

  return (
    <section className={s.section}>
      {catalog.tools.length === 0 && <p className={s.text}>{t('mcp_insights.no_tools')}</p>}
      <ul className={s.list}>
        {catalog.tools.map((tool) => (
          <li key={tool.name}>
            <details className='p-4'>
              <summary className='cursor-pointer font-medium'>{tool.title || tool.name}</summary>
              <section className='mt-3 space-y-3'>
                <p className={s.text}>
                  <code>{tool.name}</code>
                </p>
                <p className={s.text}>{tool.description}</p>
                {tool.optionalFeedback && (
                  <p className={s.text}>{t('mcp_insights.optional_feedback')}</p>
                )}
                <dl className={s.facts}>
                  <div>
                    <dt className={s.labelMuted}>{t('mcp_insights.returned_fields')}</dt>
                    <dd>
                      <code>{tool.returnType}</code>
                      <p className={s.text}>
                        {t('mcp_insights.default_selection')} <code>{tool.defaultSelection}</code>
                      </p>
                    </dd>
                  </div>
                  {tool.requiredActions.length > 0 && (
                    <div>
                      <dt className={s.labelMuted}>{t('mcp_insights.permissions')}</dt>
                      <dd>
                        <ul>
                          {tool.requiredActions.map((action) => (
                            <li key={action}>
                              <code>{action}</code>
                            </li>
                          ))}
                        </ul>
                      </dd>
                    </div>
                  )}
                  <div>
                    <dt className={s.labelMuted}>{t('mcp_insights.channels')}</dt>
                    <dd>
                      <ul>
                        {tool.channels.map((channel) => {
                          const requirements = [
                            ...channel.oauthScopes,
                            ...channel.clientFlags,
                            ...channel.originFlags,
                          ]
                          return (
                            <li key={channel.name}>
                              {t(
                                channel.name === 'manual_stdio'
                                  ? 'mcp_insights.channel_manual_stdio'
                                  : 'mcp_insights.channel_hosted_oauth',
                              )}
                              {requirements.length > 0 && (
                                <ul>
                                  {requirements.map((value) => (
                                    <li key={value}>
                                      <code>{value}</code>
                                    </li>
                                  ))}
                                </ul>
                              )}
                            </li>
                          )
                        })}
                      </ul>
                    </dd>
                  </div>
                </dl>
                <div>
                  <h2 className={s.title}>{t('mcp_insights.input_schema')}</h2>
                  <pre className={s.code}>{JSON.stringify(tool.inputSchema, null, 2)}</pre>
                </div>
                <Link
                  to='/mcp-insights'
                  className={s.link}
                  search={{ ...search, view: 'overview', tool: tool.name, result: undefined }}
                >
                  {t('mcp_insights.tool_statistics')}
                </Link>
              </section>
            </details>
          </li>
        ))}
      </ul>
    </section>
  )
}
