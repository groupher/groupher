'use client'

import { useIsMutating, useMutation, useQueryClient } from '@tanstack/react-query'
import type { DocumentNode } from 'graphql'
import { clone } from 'ramda'

import { browserGraphQLRequest } from '~/graphql/client'
import useTrans from '~/hooks/useTrans'
import { dsbMutationKeys } from '~/query'
import { invalidate, QueryInvalidation } from '~/query/invalidation'
import { runCmdIntent } from '~/query/mutation/cmdIntent'
import { executeCommand } from '~/query/mutation/optimistic/execute'
import type { TDsbFieldMap } from '~/spec'
import useAccount from '~/stores/account/hooks'
import { writeDemoFields } from '~/stores/dsbShell/demoFields'
import type { TDsbShellStore } from '~/stores/dsbShell/spec'
import { toast } from '~/ui/Toaster'
import type { TDsbEditableFieldKey, TDsbFieldKey } from '~/unit/DsbThread/spec'

import type { TDsbConfirmedReader } from './dsb/types'

export type TDsbSaveExecution = {
  community: string
  demoMode: boolean
  dashboardStore: TDsbShellStore
  execute: (commandId: string) => Promise<unknown>
  schema: DocumentNode
  params: Record<string, unknown>
  field: TDsbFieldKey
  submitted: Partial<TDsbFieldMap>
  savedFields: readonly TDsbEditableFieldKey[]
  readConfirmed?: TDsbConfirmedReader
  afterConfirmed?: (data: unknown) => void
}

type TArgs = {
  community: string
}

/** Owns only transport lifecycle, editor reconcile, and current-query refresh. */
export default function useDsbSaveRunner({ community }: TArgs) {
  const queryClient = useQueryClient()
  const { t } = useTrans()
  const account = useAccount()
  const accountScope = account.accountScope
  const mutationKey = dsbMutationKeys.save(community)

  const applyConfirmed = (
    request: TDsbSaveExecution,
    confirmed: Partial<TDsbFieldMap>,
    data: unknown,
  ): void => {
    // Mutation responses never seed the dsb query cache (§140): the current
    // query refreshed below is the single source of truth. Only the editor's
    // local store is reconciled here.
    request.dashboardStore.reconcile({
      fields: request.savedFields,
      submitted: request.submitted,
      confirmed,
    })
    request.afterConfirmed?.(data)
  }

  const confirm = (request: TDsbSaveExecution, data: unknown): void => {
    const responsePatch = request.readConfirmed?.(data) ?? {}
    const confirmed = {} as Partial<TDsbFieldMap>

    for (const field of request.savedFields) {
      const responseValue = responsePatch[field]
      confirmed[field] =
        responseValue === undefined
          ? (clone(request.submitted[field]) as never)
          : (clone(responseValue) as never)
    }

    void invalidate(queryClient, QueryInvalidation.community.dashboard(request.community))

    applyConfirmed(request, confirmed, data)
  }

  const saveMutation = useMutation({
    mutationKey,
    mutationFn: async (request: TDsbSaveExecution) => {
      if (request.demoMode) {
        writeDemoFields(request.community, request.submitted)
        return null
      }

      if (!accountScope) {
        return executeCommand<{ commandId: string }, unknown>({
          request: ({ commandId }) => request.execute(commandId),
          variables: {},
        })
      }

      return runCmdIntent<unknown>({
        accountScope,
        operation: 'dashboard.update_section',
        targetKey: `community:${request.community}`,
        target: { community: request.community },
        input: {
          field: request.field,
          // Persist the exact GraphQL variables (incl. expected revision) so a
          // retry rebuilds the original request instead of the editor's current
          // draft (P1-1).
          params: request.params,
        },
        executor: (intent) => {
          const { params } = intent.input as { params: Record<string, unknown> }
          return browserGraphQLRequest(request.schema, {
            ...params,
            commandId: intent.commandId,
          })
        },
      })
    },
    onSuccess: (data, request) => {
      if (request.demoMode) {
        applyConfirmed(request, clone(request.submitted), null)
      } else {
        confirm(request, data)
      }
      toast(t('dsb.appearance.saved'))
    },
    onError: (error) => {
      console.error('## save dashboard field error: ', error)
      toast(String(error), 'error')
    },
  })

  return {
    save: saveMutation.mutate,
    isPending: useIsMutating({ mutationKey }) > 0,
    error:
      saveMutation.variables?.community === community ? (saveMutation.error as Error | null) : null,
  }
}
