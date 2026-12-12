import useTrans from '~/hooks/useTrans'

import type { Channel } from './agents'

const tabs = [
  [
    'posts',
    'M4 3h12a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2H8l-5 3v-3a2 2 0 0 1-1-2V5a2 2 0 0 1 2-2ZM6 7h8M6 11h5',
  ],
  ['log', 'M3 8V3m0 5h5M3 8a7.5 7.5 0 1 1 0 5m7-7v4l3 2'],
  [
    'board',
    'M4 3h12a2 2 0 0 1 2 2v10a2 2 0 0 1-2 2H4a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2Zm2 4v6m4-6v3m4-3v5',
  ],
  ['docs', 'M10 5Q6 2 2 4v12q4-2 8 1 4-3 8-1V4q-4-2-8 1v12'],
] as const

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
      {tabs.map(([key, path], index) => (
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
            onChannel(tabs[next][0])
          }}
        >
          <svg aria-hidden='true' viewBox='0 0 20 20'>
            <path d={path} />
          </svg>
          {t(`landing.mcp.${key}` as const)}
        </button>
      ))}
    </div>
  )
}
