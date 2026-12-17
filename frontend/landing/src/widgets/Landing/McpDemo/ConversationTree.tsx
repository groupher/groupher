import useTrans from '~/hooks/useTrans'

import type { Example } from './agents'

const conversations = [
  ['read', 'latest'],
  ['write', 'write.action'],
  ['log', 'log'],
  ['board', 'tickets'],
  ['docs', 'docs'],
] as const

type Props = {
  example: Example
  onSelect: (example: Example) => void
}

export default function ConversationTree({ example, onSelect }: Props) {
  const { t } = useTrans()
  return (
    <aside className='mcp-tree' aria-label={t('landing.mcp.examples')}>
      <div className='mcp-tree-label'>{t('landing.mcp.demo')}</div>
      <div className='mcp-ghost' aria-hidden='true'>
        <i />
        <i />
        <i />
      </div>
      <div className='mcp-folder'>
        <svg viewBox='0 0 20 20' aria-hidden='true'>
          <path d='M2 6V4a1 1 0 0 1 1-1h5l2 2h7a1 1 0 0 1 1 1v9a1 1 0 0 1-1 1H3a1 1 0 0 1-1-1V6Zm0 2h16' />
        </svg>
        {t('landing.mcp.community')}
      </div>
      <div className='mcp-threads'>
        {conversations.map(([key, label]) => (
          <button
            key={key}
            type='button'
            aria-pressed={key === example}
            onClick={() => onSelect(key)}
          >
            {t(`landing.mcp.${label}` as const)}
          </button>
        ))}
      </div>
      <div className='mcp-ghost' aria-hidden='true'>
        <i />
        <i />
        <i />
        <i />
      </div>
      <div className='mcp-ghost' aria-hidden='true'>
        <i />
        <i />
      </div>
    </aside>
  )
}
