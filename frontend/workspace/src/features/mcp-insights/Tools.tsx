import { Link } from '@tanstack/react-router'

import useTrans from '~/hooks/useTrans'

import catalog from '../../../../../packages/contracts/mcp-tools.contract.json'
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
                      <ul>
                        {tool.returnedFields.map((field) => (
                          <li key={field}>
                            <code>{field}</code>
                          </li>
                        ))}
                      </ul>
                    </dd>
                  </div>
                  <div>
                    <dt className={s.labelMuted}>{t('mcp_insights.permissions')}</dt>
                    <dd>
                      <ul>
                        {tool.permissions.map((permission) => (
                          <li key={permission}>
                            <code>{permission}</code>
                          </li>
                        ))}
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
