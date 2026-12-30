import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query'
import { useState } from 'react'

import { browserGraphQLRequest } from '~/graphql/client'
import useTrans from '~/hooks/useTrans'
import { createCommandHandle, executeCommand } from '~/query/mutation/optimistic/execute'
import useAccount from '~/stores/account/hooks'
import useCommunity from '~/stores/community/hooks'
import useWorkspaceEditGuard from '~/unit/DsbThread/SideMenu/useWorkspaceEditGuard'

import { pendingCommand } from './job'
import useSalon from './salon/job_targets'
import S from './schema'

type Props = {
  onJobChange: (job: string) => Promise<void>
}

type Change = { connectionId: string; version: string; disconnect: boolean }

export default function SourceManager({ onJobChange }: Props) {
  const { t } = useTrans()
  const s = useSalon()
  const { slug: community } = useCommunity()
  const { accountScope } = useAccount()
  const [confirm, setConfirm] = useState<string | null>(null)
  const options = { accountScope: accountScope ?? undefined }
  const client = useQueryClient()
  const queryKey = ['docs-import-sources', accountScope, community] as const
  const sources = useQuery({
    queryKey,
    gcTime: 0,
    enabled: !!accountScope,
    queryFn: async ({ signal }) => {
      try {
        const result = await browserGraphQLRequest(S.sources, { community }, { ...options, signal })
        return result.docImportSources
      } catch (error) {
        if (!signal.aborted) client.setQueryData(queryKey, [])
        throw error
      }
    },
    retry: false,
  })
  const change = useMutation({
    mutationFn: async (intent: Change) => {
      if (!accountScope) throw new Error('IMPORT_SESSION_REQUIRED')
      const pending = pendingCommand(
        accountScope,
        community,
        intent,
        () => createCommandHandle({}).commandId,
      )
      const { connectionId, version, disconnect } = intent
      const result = await executeCommand({
        commandId: pending.commandId,
        variables: { community, connectionId, version },
        request: async (variables) => {
          if (disconnect) {
            const result = await browserGraphQLRequest(S.disconnectSource, variables, options)
            if (result.disconnectDocImportSource.connectionId !== connectionId)
              throw new Error('INVALID_SOURCE')
            return null
          }
          const result = await browserGraphQLRequest(S.checkSource, variables, options)
          return result.checkDocImportSource.jobId
        },
      })
      if (result) await onJobChange(result)
      pending.clear()
    },
    onSettled: () => {
      setConfirm(null)
      void sources.refetch()
    },
  })
  useWorkspaceEditGuard(false, change.isPending)
  const busy = change.isPending || sources.isFetching || sources.isError
  const visible = sources.isError || !accountScope ? undefined : sources.data
  return (
    <div className={s.wrapper}>
      {(sources.isError || change.isError) && (
        <p role='alert'>{t('dsb.doc.bulk_import.job.sourceFailed')}</p>
      )}
      {sources.isPending && <p>{t('dsb.doc.bulk_import.job.loading')}</p>}
      {visible?.length === 0 && <p>{t('dsb.doc.bulk_import.job.noSources')}</p>}
      {visible?.map((source) => {
        const { connectionId, version, actions } = source
        const identity = JSON.stringify([accountScope, community, connectionId, version])
        const check = () => change.mutate({ connectionId, version, disconnect: false })
        return (
          <section key={connectionId} className={s.changes}>
            <h3>
              {source.repo ?? source.sourceKey} {source.branch} {source.contentRoot}
            </h3>
            {source.mappings.map((mapping) => (
              <div
                key={JSON.stringify([mapping.sourceCollectionKey, mapping.collectionId])}
                className={s.item}
              >
                <span>
                  {mapping.sourceCollectionKey} → {mapping.collectionSlug}
                </span>
                <span>
                  {mapping.sourceRevision} {mapping.syncedAt}
                </span>
              </div>
            ))}
            {source.platform === 'archive' && <p>{t('dsb.doc.bulk_import.job.reupload')}</p>}
            {source.status === 'disabled' && <p>{t('dsb.doc.bulk_import.job.disconnected')}</p>}
            <div className={s.row}>
              {actions.includes('check_updates') && (
                <button type='button' disabled={busy} onClick={check}>
                  {t('dsb.doc.bulk_import.job.checkUpdates')}
                </button>
              )}
              {actions.includes('adjust_mappings') && (
                <button type='button' disabled={busy} onClick={check}>
                  {t('dsb.doc.bulk_import.job.adjustMappings')}
                </button>
              )}
              {actions.includes('disconnect') && (
                <button type='button' disabled={busy} onClick={() => setConfirm(identity)}>
                  {t('dsb.doc.bulk_import.job.disconnect')}
                </button>
              )}
            </div>
            {confirm === identity && actions.includes('disconnect') && (
              <div role='alert'>
                <p>{t('dsb.doc.bulk_import.job.disconnectHint')}</p>
                <button type='button' disabled={busy} onClick={() => setConfirm(null)}>
                  {t('dsb.doc.bulk_import.job.cancel')}
                </button>
                <button
                  type='button'
                  disabled={busy}
                  onClick={() => change.mutate({ connectionId, version, disconnect: true })}
                >
                  {t('dsb.doc.bulk_import.job.disconnectConfirm')}
                </button>
              </div>
            )}
          </section>
        )
      })}
    </div>
  )
}
