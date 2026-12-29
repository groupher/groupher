import { useQuery } from '@tanstack/react-query'
import { useState } from 'react'

import useTrans from '~/hooks/useTrans'
import {
  confirmVerification,
  emailSettings,
  requestVerification,
  saveEmailSettings,
} from '~/query/inbox'
import useAccountRequest from '~/stores/account/useAccountRequest'

import useSalon from './salon/settings'

export default function EmailSettings({ scope }: { scope: string }) {
  const s = useSalon()
  const { t } = useTrans()
  const accountRequest = useAccountRequest()
  const settings = useQuery(emailSettings(scope))
  const [token, setToken] = useState('')
  const [busy, setBusy] = useState(false)
  const [failed, setFailed] = useState(false)
  const [requested, setRequested] = useState(false)

  const update = async (action: 'request' | 'confirm' | 'toggle') => {
    if (!settings.data || busy) return
    setBusy(true)
    setFailed(false)
    setRequested(false)
    try {
      const account = accountRequest()
      if (account.accountScope !== scope) return
      if (action === 'request') {
        await requestVerification(account)
        setRequested(true)
        setToken('')
      } else if (action === 'confirm') {
        await confirmVerification(account, token.trim())
        setToken('')
      } else {
        const { enabled, revision } = settings.data
        await saveEmailSettings(account, { enabled: !enabled, revision })
      }
    } catch {
      setFailed(true)
    } finally {
      await settings.refetch()
      setBusy(false)
    }
  }

  const current = settings.isSuccess && !settings.isPaused && !settings.isFetching && settings.data
  return (
    <fieldset className={s.group} disabled={busy}>
      <legend className={s.title}>{t('inbox.email')}</legend>
      {current && (
        <>
          <label className={s.label}>
            <input
              type='checkbox'
              checked={current.enabled}
              disabled={!current.verified}
              onChange={() => update('toggle')}
            />
            {t('inbox.email')}
          </label>
          <span role='status'>{t(current.verified ? 'inbox.verified' : 'inbox.unverified')}</span>
          {!current.verified && (
            <>
              <button type='button' className={s.button} onClick={() => update('request')}>
                {t('inbox.requestVerification')}
              </button>
              {requested && <span role='status'>{t('inbox.requested')}</span>}
              <label className={s.label}>
                {t('inbox.token')}
                <input
                  className={s.input}
                  autoComplete='one-time-code'
                  value={token}
                  onChange={(event) => setToken(event.target.value)}
                />
              </label>
              <button
                type='button'
                className={s.button}
                disabled={!token.trim()}
                onClick={() => update('confirm')}
              >
                {t('inbox.confirmVerification')}
              </button>
            </>
          )}
        </>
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
