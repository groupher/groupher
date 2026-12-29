import { memo } from 'react'

import useTrans from '~/hooks/useTrans'

import type { Channel, Example } from './agents'
import Forum from './Forum'
import PreviewTabs from './PreviewTabs'

type Props = {
  id: Example
  channel: Channel
  onChannel: (channel: Channel) => void
  updated: boolean
}
function Preview({ id, channel, onChannel, updated }: Props) {
  const { t } = useTrans()
  return (
    <div className='mcp-preview'>
      <div className='mcp-window' data-channel={channel}>
        <div className='mcp-browser' aria-hidden='true'>
          <span className='mcp-lights' />
          <div className='mcp-address'>
            <svg viewBox='0 0 16 16'>
              <rect x='3.5' y='7' width='9' height='7' rx='1.5' />
              <path d='M5 7V5a3 3 0 0 1 6 0v2' />
            </svg>
            groupher.com
          </div>
          <svg viewBox='0 0 16 16'>
            <path d='M8 3v10M3 8h10' />
          </svg>
        </div>
        <PreviewTabs channel={channel} onChannel={onChannel} />
        <div role='tabpanel' id='mcp-panel' aria-labelledby={`mcp-tab-${channel}`} tabIndex={0}>
          {channel === 'posts' && <Forum updated={updated} writing={id === 'write'} />}
          {channel === 'log' && (
            <div className='mcp-releases'>
              {updated && (
                <article className='mcp-result'>
                  <small>v2.4</small>
                  <b>{t('landing.mcp.release')}</b>
                  <p>{t('landing.mcp.releaseBody')}</p>
                </article>
              )}
              <article>
                <small>v2.3</small>
                <b>{t('landing.mcp.search')}</b>
                <p>{t('landing.mcp.searchRelease')}</p>
              </article>
              <article>
                <small>v2.2</small>
                <b>{t('landing.mcp.history')}</b>
                <p>{t('landing.mcp.historyRelease')}</p>
              </article>
              {!updated && (
                <article>
                  <small>v2.1</small>
                  <b>{t('landing.mcp.saveTitle')}</b>
                  <p>{t('landing.mcp.saveRelease')}</p>
                </article>
              )}
            </div>
          )}
          {channel === 'docs' && (
            <div className='mcp-guide'>
              <h3>{t('landing.mcp.guide')}</h3>
              <p>{t('landing.mcp.save')}</p>
              <section>
                <b>{t('landing.mcp.saveTitle')}</b>
                <p>{t('landing.mcp.saveGuide')}</p>
              </section>
              {updated && (
                <section className='mcp-result'>
                  <b>{t('landing.mcp.sync')}</b>
                  <p>{t('landing.mcp.syncBody')}</p>
                </section>
              )}
              <section>
                <b>{t('landing.mcp.findTitle')}</b>
                <p>{t('landing.mcp.findGuide')}</p>
              </section>
            </div>
          )}
          {channel === 'board' && (
            <div className='mcp-board'>
              {(['plan', 'progress'] as const).map((key) => (
                <div key={key}>
                  <b>{t(`landing.mcp.${key}` as const)}</b>
                  {updated === (key === 'progress') && (
                    <article className={updated ? 'mcp-result' : ''}>
                      <small>#42</small>
                      {t('landing.mcp.release')}
                    </article>
                  )}
                  <article>
                    <small>{key === 'plan' ? '#41' : '#39'}</small>
                    {t(key === 'plan' ? 'landing.mcp.shareTask' : 'landing.mcp.syncTask')}
                  </article>
                  <article>
                    <small>{key === 'plan' ? '#38' : '#37'}</small>
                    {t(key === 'plan' ? 'landing.mcp.history' : 'landing.mcp.search')}
                  </article>
                </div>
              ))}
            </div>
          )}
        </div>
      </div>
    </div>
  )
}
export default memo(Preview)
