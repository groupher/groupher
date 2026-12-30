'use client'

import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query'
import { useState } from 'react'

import { browserGraphQLRequest, GraphQLRequestError } from '~/graphql/client'
import useTrans from '~/hooks/useTrans'
import { createCommandHandle, executeCommand } from '~/query/mutation/optimistic/execute'
import useAccount from '~/stores/account/hooks'
import useCommunity from '~/stores/community/hooks'
import useWorkspaceEditGuard from '~/unit/DsbThread/SideMenu/useWorkspaceEditGuard'

import { canConfirmJob, decodeJob, githubSource, isActiveJob, pendingCommand } from './job'
import S from './schema'
import type { TImportDecision, TImportJob, TImportSource, TImportTarget } from './spec'

type Action =
  | { type: 'start'; source: TImportSource }
  | { type: 'cancel'; jobId: string }
  | { type: 'retry'; jobId: string; planRevision: number; retryGeneration: string }
  | { type: 'confirm'; jobId: string; planRevision: number; decisions: TImportDecision[] }
  | {
      type: 'selectTargets'
      jobId: string
      planRevision: number
      targets: TImportTarget[]
      decisions: TImportDecision[]
    }

const importErrorKey = (error: unknown) => {
  const detail = error instanceof GraphQLRequestError ? error.errors[0] : undefined
  const code = detail?.extensions?.reasonCode ?? detail?.extensions?.code
  if (code === 'import_intent_conflict' || code === 4580) return 'dsb.doc.bulk_import.job.stale'
  if (code === 'import_forbidden') return 'dsb.doc.bulk_import.job.forbidden'
  return 'dsb.doc.bulk_import.job.failed'
}

const jobKey = (scope: string, community: string, jobId?: string) =>
  ['docs-import', scope, community, jobId] as const

/** The URL identifies the Job. Leaving this page never cancels a server task. */
export default function useLogic(
  jobId: string | undefined,
  onJobChange: (job?: string) => Promise<void>,
) {
  const { slug: community } = useCommunity()
  const { accountScope } = useAccount()
  const { t } = useTrans()
  const client = useQueryClient()
  const [repoUrl, setRepoUrl] = useState('')
  const [branch, setBranch] = useState('main')
  const [contentRoot, setContentRoot] = useState('.')
  const [invalidSource, setInvalidSource] = useState(false)
  const scope = accountScope ?? ''
  const options = { accountScope: accountScope ?? undefined }
  const queryKey = jobKey(scope, community, jobId)
  const query = useQuery({
    queryKey,
    enabled: !!jobId && !!scope,
    queryFn: async ({ signal }) => {
      const result = await browserGraphQLRequest(
        S.job,
        { community, jobId: jobId! },
        { ...options, signal },
      )
      if (!result.importJob || result.importJob.jobId !== jobId) {
        throw new Error('IMPORT_JOB_UNAVAILABLE')
      }
      return decodeJob(result.importJob)
    },
    refetchInterval: ({ state }) =>
      !state.error && state.data && isActiveJob(state.data.status) ? 1_200 : false,
    retry: false,
  })
  const action = useMutation({
    mutationFn: async (input: Action): Promise<TImportJob> => {
      if (!scope) throw new Error('IMPORT_SESSION_REQUIRED')
      if (input.type === 'cancel') {
        const result = await browserGraphQLRequest(
          S.cancel,
          { community, jobId: input.jobId },
          options,
        )
        if (!result.cancelDocImport) throw new Error('IMPORT_CANCEL_FAILED')
        return decodeJob(result.cancelDocImport)
      }
      if (input.type === 'selectTargets') {
        const result = await browserGraphQLRequest(
          S.selectTargets,
          {
            community,
            jobId: input.jobId,
            planRevision: input.planRevision,
            targets: input.targets,
            decisions: input.decisions,
          },
          options,
        )
        if (!result.selectDocImportTargets) throw new Error('IMPORT_TARGETS_FAILED')
        return decodeJob(result.selectDocImportTargets)
      }

      const intent =
        input.type === 'start'
          ? input.source
          : input.type === 'confirm'
            ? { jobId: input.jobId, planRevision: input.planRevision, decisions: input.decisions }
            : {
                jobId: input.jobId,
                planRevision: input.planRevision,
                retryGeneration: input.retryGeneration,
              }
      const pending = pendingCommand(
        scope,
        community,
        intent,
        () => createCommandHandle({}).commandId,
      )
      const result = await executeCommand({
        commandId: pending.commandId,
        variables: { community },
        request: async (variables: { community: string; commandId: string }) => {
          if (input.type === 'confirm') {
            const response = await browserGraphQLRequest(
              S.confirm,
              {
                community,
                jobId: input.jobId,
                planRevision: input.planRevision,
                decisions: input.decisions,
                commandId: variables.commandId,
              },
              options,
            )
            return response.confirmDocImport
          }
          if (input.type === 'start') {
            const response = await browserGraphQLRequest(
              S.start,
              { community, source: input.source, commandId: variables.commandId },
              options,
            )
            return response.startDocImport
          }
          const response = await browserGraphQLRequest(
            S.retry,
            {
              community,
              jobId: input.jobId,
              retryGeneration: input.retryGeneration,
              commandId: variables.commandId,
            },
            options,
          )
          return response.retryDocImport
        },
      })
      if (!result) throw new Error('IMPORT_JOB_UNAVAILABLE')
      const job = decodeJob(result)
      if (input.type === 'start') {
        client.setQueryData(jobKey(scope, community, job.jobId), job)
        await onJobChange(job.jobId)
      }
      pending.clear()
      return job
    },
    onSuccess: async (job) => {
      if (jobId !== job.jobId) return
      const key = jobKey(scope, community, job.jobId)
      await client.cancelQueries({ queryKey: key, exact: true })
      client.setQueryData(key, job)
    },
    onError: () => {
      if (jobId) void query.refetch()
    },
  })
  const editing = !jobId && !!(repoUrl || branch !== 'main' || contentRoot !== '.')
  useWorkspaceEditGuard(editing, action.isPending)

  const start = (source: TImportSource) => {
    setInvalidSource(false)
    if (!action.isPending) action.mutate({ type: 'start', source })
  }
  const analyze = () => {
    const source = githubSource(repoUrl, branch, contentRoot)
    setInvalidSource(!source)
    if (source) start(source)
  }

  return {
    repoUrl,
    setRepoUrl,
    branch,
    setBranch,
    contentRoot,
    setContentRoot,
    analyze,
    start,
    job: query.isError ? undefined : query.data,
    busy: action.isPending,
    loading: query.isPending && !!jobId,
    error: invalidSource
      ? t('dsb.doc.bulk_import.job.invalid_source')
      : action.isError || query.isError
        ? t(importErrorKey(action.error ?? query.error))
        : '',
    refresh: () => void query.refetch(),
    cancel: () => jobId && action.mutate({ type: 'cancel', jobId }),
    retry: () => {
      const job = query.data
      if (!jobId || query.isError || action.isPending || !job?.retryGeneration || !job.retryable)
        return
      action.mutate({
        type: 'retry',
        jobId,
        planRevision: job.planRevision,
        retryGeneration: job.retryGeneration,
      })
    },
    confirm: () => {
      const job = query.data
      if (!jobId || query.isError || action.isPending || !job?.plan || !canConfirmJob(job)) return
      action.mutate({
        type: 'confirm',
        jobId,
        planRevision: job.planRevision,
        decisions: job.plan.decisions,
      })
    },
    selectTargets: (targets: TImportTarget[], decisions: TImportDecision[]) => {
      if (!jobId || !query.data || query.isError) return
      action.mutate({
        type: 'selectTargets',
        jobId,
        planRevision: query.data.planRevision,
        targets,
        decisions,
      })
    },
    reset: () => {
      action.reset()
      setInvalidSource(false)
      void onJobChange()
    },
  }
}
