import * as Icon from '@groupher/icons/site'

import useTrans from '~/hooks/useTrans'
import CopyButton from '~/ui/Buttons/CopyButton'
import Tooltip from '~/ui/Tooltip'

import useSalon from './salon/mcp'

const endpoint = 'https://mcp.groupher.com'

export default function McpGuide() {
  const { t } = useTrans()
  const s = useSalon()
  return (
    <section className={s.section}>
      <div className='space-y-1'>
        <div className={s.row}>
          <h2 className={s.title}>{t('dsb.mcp.connect')}</h2>
          <Tooltip
            accessibleContent
            maxWidth={344}
            placement='top'
            content={
              <div className={s.guide}>
                <p className={s.guideTitle}>{t('dsb.mcp.guide')}</p>
                <ol className={s.steps}>
                  {(['register', 'configure', 'consent'] as const).map((step, index) => (
                    <li key={step} className={s.step}>
                      <span aria-hidden className={s.number}>
                        {index + 1}
                      </span>
                      <div>
                        <p className={s.stepTitle}>{t(`dsb.mcp.${step}_title`)}</p>
                        <p className={s.stepDetail}>{t(`dsb.mcp.${step}`)}</p>
                      </div>
                    </li>
                  ))}
                </ol>
              </div>
            }
          >
            <button type='button' className={s.info} aria-label={t('dsb.mcp.guide')}>
              <Icon.Info aria-hidden className={s.infoIcon} />
            </button>
          </Tooltip>
        </div>
        <p className={s.muted}>{t('dsb.mcp.intro')}</p>
      </div>
      <div className={s.endpoint}>
        <code className={s.url}>{endpoint}</code>
        <CopyButton value={endpoint} />
      </div>
    </section>
  )
}
