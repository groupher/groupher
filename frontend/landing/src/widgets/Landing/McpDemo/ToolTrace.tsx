import { Fragment } from 'react'

import useTrans from '~/hooks/useTrans'

import type { Example } from './agents'

type Props = {
  example: Example
  received: boolean
}

export default function ToolTrace({ example, received }: Props) {
  const { t } = useTrans()
  const details = {
    read: {
      args: 'query="offline"  sort="replies"  limit=1',
      rows: [
        ['title', t('landing.mcp.offline')],
        ['tag', t('landing.mcp.editorTag')],
        ['excerpt', t('landing.mcp.offlineBody')],
        ['upvotes', 124],
        ['replies', 38],
      ],
    },
    write: {
      args: 'channel="posts"  publish=true',
      rows: [
        ['channel', t('landing.mcp.posts')],
        ['title', t('landing.mcp.test')],
        ['tag', t('landing.mcp.betaTag')],
        ['body', t('landing.mcp.invite')],
      ],
    },
    log: {
      args: 'version="v2.4"  publish=true',
      rows: [
        ['channel', t('landing.mcp.log')],
        ['version', 'v2.4'],
        ['title', t('landing.mcp.release')],
        ['body', t('landing.mcp.releaseBody')],
      ],
    },
    board: {
      args: 'ticket=42  status="in_progress"',
      rows: [
        ['board', t('landing.mcp.board')],
        ['ticket', '#42'],
        ['title', t('landing.mcp.release')],
        ['from', t('landing.mcp.plan')],
        ['to', t('landing.mcp.progress')],
      ],
    },
    docs: {
      args: 'page="drafts"  action="insert_section"',
      rows: [
        ['page', t('landing.mcp.guide')],
        ['after', t('landing.mcp.saveTitle')],
        ['section', t('landing.mcp.sync')],
        ['body', t('landing.mcp.syncBody')],
      ],
    },
  }[example]
  return (
    <div className='mcp-trace'>
      <code>└ {details.args}</code>
      {received && (
        <dl>
          {details.rows.map(([key, value]) => (
            <Fragment key={key}>
              <dt>{key}</dt>
              <dd>{value}</dd>
            </Fragment>
          ))}
        </dl>
      )}
    </div>
  )
}
