import { useQueryClient } from '@tanstack/react-query'
import { useState } from 'react'

import { browserGraphQLRequest } from '~/graphql/client'
import useTrans from '~/hooks/useTrans'
import { dsbKeys } from '~/query'
import { invalidate, QueryInvalidation } from '~/query/invalidation'
import { runCmdIntent } from '~/query/mutation/cmdIntent'
import type { TDsb } from '~/spec'
import useAccount from '~/stores/account/hooks'
import useAccountRequest from '~/stores/account/useAccountRequest'
import useDsb from '~/stores/dsb/hooks'
import { writeDemoFields } from '~/stores/dsbShell/demoFields'
import { useDsbShellSession } from '~/stores/dsbShell/hooks'
import useDsbShell, { useDsbShellStore } from '~/stores/dsbShell/hooks'

import { dashboardSaveError } from '../saveError'
import { updateDashboardPagiMode } from '../schema/settings'
import ModeOptions from './ModeOptions'
import useSalon from './salon/settings'

/** Edits the one community preference shared by feeds and the root comment list. */
export default function PagiModeSettings() {
  const s = useSalon()
  const { t } = useTrans()
  const { community, demoMode } = useDsbShellSession()
  const { accountScope } = useAccount()
  const accountRequest = useAccountRequest()
  const dashboard = useDsb()
  const dsb$ = useDsbShell()
  const liveDsb$ = useDsbShellStore()
  const client = useQueryClient()
  const [saving, setSaving] = useState(false)
  const [error, setError] = useState<string | null>(null)
  const current = dsb$.original.pagiMode ?? dashboard.pagiMode ?? 'PAGE'
  const currentMobile =
    dsb$.original.pagiMobileMode ?? dashboard.pagiMobileMode ?? 'INFINITE_SCROLL'
  const mode = dsb$.pagiMode
  const mobileMode = dsb$.pagiMobileMode
  const save = async () => {
    setError(null)
    const submitted = { pagiMode: mode, pagiMobileMode: mobileMode }

    // Demo communities persist locally: a logged-out demo visitor has no
    // account scope, so this must run before the intent-ledger guard below.
    if (demoMode) {
      writeDemoFields(community, submitted)
      liveDsb$.reconcile({
        fields: ['pagiMode', 'pagiMobileMode'],
        submitted,
        confirmed: submitted,
      })
      return
    }

    // The intent ledger is keyed by account; without a scope there is nothing to
    // recover a lost response from, so wait for the account instead of sending
    // an untracked command.
    if (!accountScope) return

    setSaving(true)
    try {
      const { signal } = accountRequest()
      const params = {
        community,
        mode,
        mobileMode,
        expectedRevision: dashboard.pagiRevision ?? 0,
      }
      const result = await runCmdIntent({
        accountScope,
        signal,
        operation: 'dashboard.update_section',
        targetKey: `community:${community}`,
        target: { community },
        input: { field: 'pagi_mode', params },
        executor: (intent) => {
          const { params: persisted } = intent.input as { params: typeof params }
          return browserGraphQLRequest(
            updateDashboardPagiMode,
            {
              ...persisted,
              commandId: intent.commandId,
            },
            { signal, accountScope },
          )
        },
      })
      if (signal.aborted) return
      const saved = result.updateDashboardPagiMode
      if (saved) {
        await invalidate(client, QueryInvalidation.community.dashboard(community))
        if (signal.aborted) return
        const current = client.getQueryData<TDsb>(dsbKeys.slug(community))
        const latest =
          current && (current.pagiRevision ?? 0) >= saved.pagiRevision ? current : saved
        const confirmed = {
          pagiMode: latest.pagiMode,
          pagiMobileMode: latest.pagiMobileMode,
        }
        liveDsb$.reconcile({
          fields: ['pagiMode', 'pagiMobileMode'],
          submitted,
          confirmed,
        })
      }
    } catch (failure) {
      setError(dashboardSaveError(failure, t))
    } finally {
      setSaving(false)
    }
  }
  return (
    <section className={s.wrapper}>
      <p className={s.hint}>{t('dsb.pagi.description')}</p>
      <ModeOptions
        name='pagi-mode'
        title={t('dsb.pagi.desktop')}
        mode={mode}
        disabled={saving}
        onChange={(value) => liveDsb$.edit('pagiMode', value)}
      />
      <ModeOptions
        name='pagi-mobile-mode'
        title={t('dsb.pagi.mobile')}
        mode={mobileMode}
        disabled={saving}
        onChange={(value) => liveDsb$.edit('pagiMobileMode', value)}
      />
      <p className={s.hint}>{t('dsb.pagi.replies')}</p>
      {error && <p role='alert'>{error}</p>}
      <button
        type='button'
        className={s.save}
        disabled={
          saving ||
          (!demoMode && !accountScope) ||
          (mode === current && mobileMode === currentMobile)
        }
        aria-busy={saving}
        onClick={() => void save()}
      >
        {t('dsb.pagi.save')}
      </button>
    </section>
  )
}
