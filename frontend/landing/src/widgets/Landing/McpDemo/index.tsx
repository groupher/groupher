import { useInView, useReducedMotion } from 'motion/react'
import { type CSSProperties, useEffect, useRef, useState } from 'react'

import THEME from '~/const/theme'
import useTrans from '~/hooks/useTrans'

import useSectionHeading from '../salon/section_heading'
import useShowcaseFrame from '../salon/showcase_frame'
import { agents, examples, type Agent, type Channel, type Example } from './agents'
import Composer from './Composer'
import mcp from './icons/mcp.svg?url'
import Preview from './Preview'

const TYPE_END = 1600
const ARRIVAL = 2400
const DONE = 3200

export default function McpDemo() {
  const { t } = useTrans()
  const heading = useSectionHeading()
  const frame = useShowcaseFrame()
  const stage = useRef<HTMLDivElement>(null)
  const visible = useInView(stage, { amount: 0.25 })
  const reduced = useReducedMotion()
  const [agent, select] = useState<Agent>(agents[0])
  const [example, setExample] = useState<Example>(agents[0].example)
  const [channel, setChannel] = useState<Channel>(examples[agents[0].example].channel)
  const [time, setTime] = useState(0)
  const finished = time >= DONE
  useEffect(() => {
    if (!visible || finished || reduced) return
    const timer = window.setInterval(() => setTime((value) => value + 40), 40)
    return () => window.clearInterval(timer)
  }, [visible, finished, reduced])
  const elapsed = reduced && visible ? DONE : time
  const phase =
    elapsed < DONE
      ? elapsed < TYPE_END
        ? 'typing'
        : elapsed < ARRIVAL
          ? 'send'
          : 'return'
      : 'done'

  const play = (value: Example, start = 0) => {
    setExample(value)
    setChannel(examples[value].channel)
    setTime(start)
  }
  return (
    <section className='mcp-demo' data-testid='mcp-demo'>
      <div className={heading.slogan}>
        <h2 className={heading.title}>{t('landing.mcp.title')}</h2>
        <p className={heading.desc}>{t('landing.mcp.desc')}</p>
      </div>
      <div
        className={`mcp-stage ${frame}`}
        data-theme={THEME.DARK}
        ref={stage}
        data-agent={agent.name}
        data-example={example}
        data-phase={phase}
        data-visible={visible}
        style={{ '--accent': agent.color } as CSSProperties}
      >
        <div className='mcp-chat'>
          <div className='mcp-agents'>
            {agents.map((item) => (
              <button
                type='button'
                key={item.name}
                aria-label={item.name}
                title={item.name}
                aria-pressed={item === agent}
                onClick={() => {
                  select(item)
                  play(item.example)
                }}
              >
                <img alt='' src={item.icon} />
              </button>
            ))}
          </div>
          <Composer
            agent={agent}
            example={example}
            phase={phase}
            progress={Math.min(1, elapsed / TYPE_END)}
            onExample={play}
            onSend={() => play(example, phase === 'typing' ? TYPE_END : 0)}
          />
        </div>
        <div className='mcp-wire' aria-hidden='true'>
          <i />
          <span>
            <img src={mcp} alt='' />
            MCP
          </span>
        </div>
        <Preview
          id={example}
          channel={channel}
          onChannel={setChannel}
          updated={elapsed >= ARRIVAL && channel === examples[example].channel}
        />
      </div>
    </section>
  )
}
