import { render, screen } from '@testing-library/react'
import { expect, it, vi } from 'vitest'

import DetectorRunStatus from './DetectorRunStatus'

vi.mock('~/hooks/useTrans', () => ({ default: () => ({ locale: 'en', t: (key: string) => key }) }))

it('keeps a failed attempt and its previous success visible when collection is unavailable', () => {
  const view = render(
    <ul>
      <DetectorRunStatus
        now={Date.parse('2026-12-18T14:00:00Z')}
        run={
          {
            detector: 'api_execution_failure_rate',
            attemptStatus: 'failed',
            attemptReason: 'collection_unavailable',
            succeededAt: '2026-12-17T14:00:00Z',
            sampleCount: 30,
          } as never
        }
      />
    </ul>,
  )
  expect(screen.getByText(/monitor.detectionFailed/)).toBeTruthy()
  expect(screen.getByText(/monitor.dataUnavailable/)).toBeTruthy()
  expect(screen.getByText(/monitor.lastDetection/).textContent).toContain('12/17/2026')
  expect(screen.queryByText(/monitor.detectionRecovered/)).toBeNull()
  view.unmount()
})

it.each([
  ['expired', null, 'monitor.detectionExpired'],
  ['succeeded', 'valid', 'monitor.detectionValid'],
  ['succeeded', 'stale', 'monitor.detectionStale'],
])('renders backend status %s / %s explicitly', (attemptStatus, evaluationStatus, label) => {
  const view = render(
    <ul>
      <DetectorRunStatus
        now={0}
        run={{ detector: 'command_pending', attemptStatus, evaluationStatus } as never}
      />
    </ul>,
  )
  expect(screen.getByText(new RegExp(label))).toBeTruthy()
  expect(screen.queryByText(/monitor.detectionUnknown/)).toBeNull()
  view.unmount()
})
