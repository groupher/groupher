import { useState } from 'react'

import useClipboard from '~/hooks/useClipboard'
import useTrans from '~/hooks/useTrans'

import { metric, ratio } from './format'
import useSalon from './salon'

type RegressionFinding = {
  title: string
  component: string
  occurrences: number
  ratioPpm: number
  metrics: unknown
  windowFrom: string
  windowUntil: string
  ingestedBefore: string
}

type RegressionEvidence = {
  callId: string
  tool: string
  failureStage?: string | null
  failureField?: string | null
  errorCode?: string | null
  mcpRelease?: string | null
}

export default function FindingRegression({
  finding,
  entries,
}: {
  finding: RegressionFinding
  entries: RegressionEvidence[]
}) {
  const s = useSalon()
  const { t, locale } = useTrans()
  const [clipboard, copy] = useClipboard()
  const [showPreview, setShowPreview] = useState(false)
  const note = [
    finding.title,
    '',
    t('mcp_insights.verified_evidence'),
    `- ${t('mcp_insights.tool')} ${finding.component}`,
    `- ${t('mcp_insights.window')} ${finding.windowFrom} – ${finding.windowUntil}`,
    `- ${t('mcp_insights.as_of')} ${finding.ingestedBefore}`,
    `- ${t('mcp_insights.occurrences')} ${finding.occurrences} · ${ratio(finding.ratioPpm, locale)}`,
    `- ${t('mcp_insights.affected_users')} ${metric(finding.metrics, 'affected_users') ?? t('mcp_insights.unknown')}`,
    `- ${t('mcp_insights.affected_communities')} ${metric(finding.metrics, 'affected_communities') ?? t('mcp_insights.unknown')}`,
    ...entries
      .slice(0, 5)
      .map(
        (entry) =>
          `- ${entry.callId} · ${[entry.tool, entry.failureStage, entry.failureField, entry.errorCode, entry.mcpRelease].filter(Boolean).join(' · ')}`,
      ),
    '',
    t('mcp_insights.evidence_context'),
    '',
    t('mcp_insights.verification_todo'),
    t('mcp_insights.regression_check'),
  ].join('\n')

  return (
    <section className='space-y-3'>
      <h3 className={s.title}>{t('mcp_insights.regression')}</h3>
      <button
        type='button'
        className={s.button}
        aria-expanded={showPreview}
        onClick={() => setShowPreview((current) => !current)}
      >
        {t('mcp_insights.preview')}
      </button>
      {showPreview && (
        <>
          <pre className={s.code}>{note}</pre>
          <button type='button' className={s.button} onClick={() => void copy(note)}>
            {t(clipboard.value === note ? 'mcp_insights.copied' : 'mcp_insights.copy_regression')}
          </button>
          {clipboard.error && (
            <p role='alert' className={s.error}>
              {clipboard.error.message}
            </p>
          )}
        </>
      )}
    </section>
  )
}
