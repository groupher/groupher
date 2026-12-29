import useTrans from '~/hooks/useTrans'

import type { Channel } from './agents'

const tabs = ['posts', 'log', 'board', 'docs'] as const

export default function PreviewTabs({
  channel,
  onChannel,
}: {
  channel: Channel
  onChannel: (value: Channel) => void
}) {
  const { t } = useTrans()
  return (
    <div className='mcp-tabs' role='tablist' aria-label='Groupher'>
      {tabs.map((key, index) => (
        <button
          key={key}
          type='button'
          role='tab'
          id={`mcp-tab-${key}`}
          aria-selected={key === channel}
          aria-controls='mcp-panel'
          tabIndex={key === channel ? 0 : -1}
          onClick={() => onChannel(key)}
          onKeyDown={(event) => {
            const targets: Record<string, number> = {
              ArrowLeft: (index + tabs.length - 1) % tabs.length,
              ArrowRight: (index + 1) % tabs.length,
              Home: 0,
              End: tabs.length - 1,
            }
            const next = targets[event.key]
            if (next === undefined) return
            event.preventDefault()
            event.currentTarget.parentElement?.querySelectorAll('button')[next]?.focus()
            onChannel(tabs[next])
          }}
        >
          {t(`landing.mcp.${key}` as const)}
        </button>
      ))}
    </div>
  )
}
