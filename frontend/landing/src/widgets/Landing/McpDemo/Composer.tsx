import useTrans from '~/hooks/useTrans'

import { type Agent, type Example, examples } from './agents'
import mcp from './icons/mcp.svg?url'

type Props = {
  agent: Agent
  example: Example
  phase: 'typing' | 'send' | 'return' | 'done'
  progress: number
  onExample: (example: Example) => void
  onSend: () => void
}

export default function Composer({ agent, example, phase, progress, onExample, onSend }: Props) {
  const { t } = useTrans()
  const prompt = t(`landing.mcp.${example}.prompt` as const)
  const typing = phase === 'typing'
  const done = phase === 'done'
  const label = t(typing ? 'landing.mcp.send' : 'landing.mcp.replay')
  const terminal = agent.name === 'Codex'
  return (
    <div className='mcp-composer'>
      <header>
        <img src={agent.icon} alt='' />
        <strong>{agent.name}</strong>
        <small>{t('landing.mcp.demo')}</small>
      </header>
      <div className='mcp-conversation'>
        {!typing && (
          <>
            <div className='mcp-message'>{prompt}</div>
            <div className='mcp-call'>
              <img src={mcp} alt='' />
              Groupher <span>/</span> <code>{examples[example].tool}</code>
              {phase === 'send' ? (
                <i />
              ) : (
                <svg viewBox='0 0 16 16' aria-hidden='true'>
                  <path d='m3 8 3 3 7-7' />
                </svg>
              )}
            </div>
          </>
        )}
        <div className='mcp-reply' aria-live='polite'>
          {!typing && (
            <>
              <img src={agent.icon} alt='' />
              {done ? t(`landing.mcp.${example}.reply` as const) : t('landing.mcp.working')}
            </>
          )}
        </div>
      </div>
      <div className='mcp-input'>
        <div className='mcp-entry'>
          {terminal && <span>› </span>}
          {typing
            ? prompt.slice(0, Math.ceil(prompt.length * progress))
            : t('landing.mcp.placeholder')}
        </div>
        <footer>
          <label className='mcp-examples'>
            <svg viewBox='0 0 20 20' aria-hidden='true'>
              <path d='M10 3v14M3 10h14' />
            </svg>
            {t(`landing.mcp.${example}.action` as const)}
            <svg viewBox='0 0 16 16' aria-hidden='true'>
              <path d='m4 6 4 4 4-4' />
            </svg>
            <select
              aria-label={t('landing.mcp.examples')}
              value={example}
              onChange={(e) => onExample(e.target.value as Example)}
            >
              {(Object.keys(examples) as Example[]).map((key) => (
                <option key={key} value={key}>
                  {t(`landing.mcp.${key}.action` as const)}
                </option>
              ))}
            </select>
          </label>
          <span className='mcp-connection'>
            <img src={mcp} alt='' />
            MCP
          </span>
          <button type='button' onClick={onSend} aria-label={label} title={label}>
            <svg viewBox='0 0 24 24' aria-hidden='true'>
              <path d={typing ? 'M12 20V4m-7 7 7-7 7 7' : 'M3 11a9 9 0 1 1 2 7M3 4v7h7'} />
            </svg>
          </button>
        </footer>
      </div>
    </div>
  )
}
