import { useMutation, useQueryClient } from '@tanstack/react-query'
import { type SubmitEvent, useId } from 'react'

import { browserGraphQLRequest } from '~/graphql/client'
import useTrans from '~/hooks/useTrans'
import { invalidatePrefix } from '~/query/invalidation'
import useAccount from '~/stores/account/hooks'

import { updateMcpFindingStatus } from './queries'
import useSalon from './salon'
import { type FindingStatus, findingStatuses } from './search'

export default function FindingStatusForm({
  findingId,
  status,
  version,
  recurrenceRelease,
}: {
  findingId: string
  status: FindingStatus
  version: number
  recurrenceRelease?: string | null
}) {
  const s = useSalon()
  const { t } = useTrans()
  const statusInputId = useId()
  const { accountScope } = useAccount()
  const client = useQueryClient()
  const save = useMutation({
    mutationFn: ({ next, release }: { next: FindingStatus; release: string }) =>
      browserGraphQLRequest(
        updateMcpFindingStatus,
        { findingId, status: next, expectedVersion: version, release },
        { accountScope: accountScope ?? undefined },
      ),
    onSuccess: async () => {
      await Promise.all([
        invalidatePrefix(client, ['platform-mcp-finding', accountScope, findingId]),
        invalidatePrefix(client, ['platform-mcp-findings', accountScope]),
      ])
    },
  })

  function submit(event: SubmitEvent<HTMLFormElement>) {
    event.preventDefault()
    const data = new FormData(event.currentTarget)
    const next = findingStatuses.find((value) => value === data.get('status'))
    if (!next || next === status) return
    const release = String(data.get('release') ?? '').trim()
    if (!release) return
    save.mutate({ next, release })
  }

  return (
    <div className='space-y-2'>
      {status === 'OPEN' && (
        <form className={s.controls} onSubmit={submit}>
          <div className={s.label}>
            <label htmlFor={statusInputId}>{t('mcp_insights.status')}</label>
            <select
              id={statusInputId}
              name='status'
              className={s.input}
              key={version}
              defaultValue=''
              required
            >
              <option value=''>{t('mcp_insights.choose_status')}</option>
              {findingStatuses
                .filter((item) => item !== 'OPEN')
                .map((item) => (
                  <option value={item} key={item}>
                    {t(`mcp_insights.status_${item}`)}
                  </option>
                ))}
            </select>
          </div>
          <label className={s.label}>
            {t('mcp_insights.disposition_release')}
            <input className={s.input} name='release' maxLength={100} required />
          </label>
          <button type='submit' className={s.button} disabled={save.isPending}>
            {t('mcp_insights.update_status')}
          </button>
        </form>
      )}
      {status !== 'OPEN' && recurrenceRelease && (
        <button
          type='button'
          className={s.button}
          disabled={save.isPending}
          onClick={() => save.mutate({ next: 'OPEN', release: recurrenceRelease })}
        >
          {t('mcp_insights.reopen')}
        </button>
      )}
      {save.isError && (
        <p role='alert' className={s.error}>
          {t('mcp_insights.update_failed')}
        </p>
      )}
      {save.isSuccess && (
        <p role='status' className={s.text}>
          {t('mcp_insights.updated')}
        </p>
      )}
    </div>
  )
}
