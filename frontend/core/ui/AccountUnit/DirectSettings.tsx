import { useQuery, useQueryClient } from '@tanstack/react-query'
import { useState } from 'react'

import useTrans from '~/hooks/useTrans'
import { directSettings, resetInbox, saveDirectSettings } from '~/query/inbox'
import { directOperationKey } from '~/query/inboxOperation'
import useAccountRequest from '~/stores/account/useAccountRequest'

import useSalon from './salon/settings'

export default function DirectSettings({ scope }: { scope: string }) {
  const s = useSalon()
  const { t } = useTrans()
  const client = useQueryClient()
  const accountRequest = useAccountRequest()
  const settings = useQuery(directSettings(scope))
  const [busy, setBusy] = useState(false)
  const [failed, setFailed] = useState(false)

  const save = async (enabled: boolean, generation: number) => {
    setBusy(true)
    setFailed(false)
    try {
      const account = accountRequest()
      if (account.accountScope !== scope) return
      const key = directOperationKey(scope)
      const intent = `${generation}:${enabled}:`
      const previous = sessionStorage.getItem(key)
      const commandId = previous?.startsWith(intent)
        ? previous.slice(intent.length)
        : crypto.randomUUID()
      const stored = intent + commandId
      sessionStorage.setItem(key, stored)
      await saveDirectSettings(account, { enabled, generation, commandId })
      if (!account.signal.aborted && sessionStorage.getItem(key) === stored) {
        sessionStorage.removeItem(key)
      }
    } catch {
      setFailed(true)
    } finally {
      await resetInbox(client, scope)
      setBusy(false)
    }
  }

  const current = settings.isSuccess && !settings.isPaused && !settings.isFetching && settings.data
  return (
    <fieldset className={s.group}>
      <legend className={s.title}>{t('inbox.inApp')}</legend>
      {current && (
        <label className={s.label}>
          <input
            type='checkbox'
            checked={current.enabled}
            disabled={busy}
            onChange={() => save(!current.enabled, current.generation)}
          />
          {t('inbox.direct')}
        </label>
      )}
      {(failed || settings.isError || settings.isPaused) && (
        <div role='alert' className={s.error}>
          {t('inbox.error')}
          <button
            type='button'
            className={s.button}
            onClick={() => {
              setFailed(false)
              void settings.refetch()
            }}
          >
            {t('inbox.retry')}
          </button>
        </div>
      )}
    </fieldset>
  )
}
