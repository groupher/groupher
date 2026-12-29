import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query'
import { useRef } from 'react'

import { browserGraphQLRequest } from '~/graphql/client'
import type {
  CommunitySubscriptionAction,
  PostSubscriptionOption,
  UpdatePostSubscriptionMutationVariables,
  UpdateTicketSubscriptionMutationVariables,
} from '~/graphql/generated/graphql'
import { communitySubscriptionKeys } from '~/query/communitySubscription'
import { invalidatePrefix } from '~/query/invalidation'
import {
  postSubscriptionChoice,
  ticketSubscriptionChoice,
  updatePostSubscription,
  updateTicketSubscription,
} from '~/schemas/pages/postSubscription'
import Button from '~/ui/Buttons/Button'

import useSalon from './salon/choice'

type TProps = {
  accountScope: string
  community: string
  innerId: number
  option: PostSubscriptionOption | 'TICKET_ACTIVITY'
}

export default function PostChoice({ accountScope, community, innerId, option }: TProps) {
  const s = useSalon()
  const client = useQueryClient()
  const pending = useRef<
    UpdatePostSubscriptionMutationVariables | UpdateTicketSubscriptionMutationVariables | null
  >(null)
  const thread: 'DOC' | 'POST' = option === 'DOC_RELEASE' ? 'DOC' : 'POST'
  const article = { community, innerId, thread }
  const labels: Record<TProps['option'], string> = {
    POST_COMMENT: '新评论',
    POST_SOLUTION: '解答变化',
    POST_REFERENCE: '新引用',
    DOC_RELEASE: '文档发布',
    TICKET_ACTIVITY: '工单进展',
  }
  const queryKey = [...communitySubscriptionKeys.prefix(accountScope), 'post', article, option]
  const choice = useQuery({
    queryKey,
    gcTime: 0,
    staleTime: 0,
    refetchOnMount: 'always',
    retry: false,
    queryFn: async ({ signal }) => {
      if (option === 'TICKET_ACTIVITY') {
        const result = await browserGraphQLRequest(
          ticketSubscriptionChoice,
          { community, innerId },
          { accountScope, signal },
        )
        return result.ticketSubscriptionChoice
      }
      return (
        await browserGraphQLRequest(
          postSubscriptionChoice,
          { article, option },
          { accountScope, signal },
        )
      ).postSubscriptionChoice
    },
  })
  const current = choice.data?.current
  const save = useMutation({
    mutationFn: async (action: CommunitySubscriptionAction) => {
      if (!choice.data) throw new Error('缺少当前绑定')
      const { scopeRef } = choice.data
      const subscriptionId = current?.subscriptionId ?? '0'
      const revision = current?.revision ?? 0
      const prior = pending.current
      const commandId =
        prior &&
        prior.action === action &&
        prior.scopeRef === scopeRef &&
        prior.subscriptionId === subscriptionId &&
        prior.revision === revision
          ? prior.commandId
          : crypto.randomUUID()
      const command = { scopeRef, subscriptionId, revision, action, commandId }
      if (option === 'TICKET_ACTIVITY') {
        const variables = { community, innerId, ...command }
        pending.current = variables
        const result = await browserGraphQLRequest(updateTicketSubscription, variables, {
          accountScope,
        })
        if (!result.updateTicketSubscription) throw new Error('订阅变更未确认')
      } else {
        const variables = { article, option, ...command }
        pending.current = variables
        const result = await browserGraphQLRequest(updatePostSubscription, variables, {
          accountScope,
        })
        if (!result.updatePostSubscription) throw new Error('订阅变更未确认')
      }
      pending.current = null
    },
    onSettled: () => invalidatePrefix(client, queryKey),
  })

  if (choice.isError) return <p role='alert'>暂时无法读取订阅</p>
  if (!choice.data || choice.isPaused || choice.isFetching) return null
  const disabled = save.isPending
  return (
    <div className={s.actions}>
      <span>{labels[option]} · 站内通知</span>
      {current && (
        <Button
          ghost
          disabled={disabled}
          onClick={() => save.mutate(current.paused ? 'RESUME' : 'PAUSE')}
        >
          {current.paused ? '恢复' : '暂停'}
        </Button>
      )}
      <Button disabled={disabled} onClick={() => save.mutate(current ? 'CANCEL' : 'SELECT')}>
        {current ? '取消订阅' : '订阅'}
      </Button>
      {current && (
        <Button
          ghost
          disabled={disabled || (current.paused && !current.emailEnabled)}
          onClick={() => save.mutate(current.emailEnabled ? 'DISABLE_EMAIL' : 'ENABLE_EMAIL')}
        >
          {current.emailEnabled ? '关闭邮件提醒' : '开启邮件提醒'}
        </Button>
      )}
      {save.isError && <p role='alert'>未能确认操作，请核对后重试</p>}
    </div>
  )
}
