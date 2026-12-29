import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query'
import { useRef, useState } from 'react'

import { browserGraphQLRequest } from '~/graphql/client'
import type {
  CommunitySubscriptionAction,
  UpdateCommunitySubscriptionMutationVariables,
} from '~/graphql/generated/graphql'
import { communityKeys } from '~/query/community'
import {
  communitySubscriptionKeys,
  communitySubscriptionQueries,
} from '~/query/communitySubscription'
import { invalidatePrefix } from '~/query/invalidation'
import { updateCommunitySubscription } from '~/schemas/pages/community'
import Button from '~/ui/Buttons/Button'

import useSalon from './salon/choice'

type TProps = { accountScope: string; community: string }

/** Applies an explicit action to the selected relationship revision. */
export default function Choice({ accountScope, community }: TProps) {
  const s = useSalon()
  const client = useQueryClient()
  const choice = useQuery(communitySubscriptionQueries.choice(accountScope, community))
  const [checked, setChecked] = useState<boolean | null>(null)
  const pending = useRef<UpdateCommunitySubscriptionMutationVariables | null>(null)
  const current = choice.data?.current
  const selected = checked ?? !!current
  const save = useMutation({
    mutationFn: async (action: CommunitySubscriptionAction) => {
      const subscriptionId = current?.subscriptionId ?? '0'
      const revision = current?.revision ?? 0
      const prior = pending.current
      const commandId =
        prior &&
        prior.action === action &&
        prior.subscriptionId === subscriptionId &&
        prior.revision === revision
          ? prior.commandId
          : crypto.randomUUID()
      const variables = { community, action, commandId, subscriptionId, revision }
      pending.current = variables
      const result = await browserGraphQLRequest(updateCommunitySubscription, variables, {
        accountScope,
      })
      if (!result.updateCommunitySubscription) throw new Error('订阅变更未确认')
      return result.updateCommunitySubscription
    },
    onSuccess: async () => {
      pending.current = null
      setChecked(null)
      await Promise.all([
        invalidatePrefix(client, communitySubscriptionKeys.prefix(accountScope)),
        invalidatePrefix(client, communityKeys.slug(community)),
      ])
    },
    onError: async () => {
      await choice.refetch()
    },
  })

  if (choice.isPending) return <p role='status'>读取订阅中</p>
  if (choice.isError || !choice.data) return <p role='alert'>暂时无法读取此社区的订阅</p>

  const available = choice.data.postAvailable
  const disabled = save.isPending || choice.isFetching
  return (
    <div className={s.wrapper}>
      <label className={s.option}>
        <input
          type='checkbox'
          checked={selected}
          disabled={disabled || (!available && !current)}
          onChange={(event) => setChecked(event.target.checked)}
        />
        公开帖子首次发布 · 站内通知
      </label>
      {!available && <p>帖子模块已关闭</p>}
      {current?.paused && <p>已暂停</p>}
      <div className={s.actions}>
        {current && selected && (
          <Button
            ghost
            disabled={disabled || (current.paused && !available)}
            onClick={() => save.mutate(current.paused ? 'RESUME' : 'PAUSE')}
          >
            {current.paused ? '恢复' : '暂停'}
          </Button>
        )}
        <Button
          disabled={disabled || selected === !!current}
          onClick={() => save.mutate(selected ? 'SELECT' : 'CANCEL')}
        >
          {selected ? '确认订阅' : '取消订阅'}
        </Button>
      </div>
      {current && (
        <Button
          ghost
          disabled={disabled || (current.paused && !current.emailEnabled)}
          onClick={() => save.mutate(current.emailEnabled ? 'DISABLE_EMAIL' : 'ENABLE_EMAIL')}
        >
          {current.emailEnabled ? '关闭邮件提醒' : '开启邮件提醒'}
        </Button>
      )}
      {save.isError && <p role='alert'>未能确认操作，请核对当前选择后重试</p>}
    </div>
  )
}
