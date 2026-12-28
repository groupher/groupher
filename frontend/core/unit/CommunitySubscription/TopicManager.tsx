import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query'
import { useRef, useState } from 'react'

import { browserGraphQLRequest } from '~/graphql/client'
import type {
  CommunitySubscriptionAction,
  OwnPostTopicsQuery,
  UpdatePostTopicMutationVariables,
} from '~/graphql/generated/graphql'
import { communitySubscriptionKeys } from '~/query/communitySubscription'
import { invalidatePrefix } from '~/query/invalidation'
import { ownPostTopics, updatePostTopic } from '~/schemas/pages/postTopics'
import Button from '~/ui/Buttons/Button'

import useSalon from './salon/topicManager'

type Topic = OwnPostTopicsQuery['ownPostTopics'][number]
type Request = Omit<UpdatePostTopicMutationVariables, 'commandId'>

/** 按账号和社区隔离条件，重试同一请求时复用原命令身份。 */
export default function TopicManager({
  accountScope,
  community,
}: {
  accountScope: string
  community: string
}) {
  const s = useSalon()
  const client = useQueryClient()
  const key = [...communitySubscriptionKeys.prefix(accountScope), 'topics', community] as const
  const [keyword, setKeyword] = useState('')
  const [fullText, setFullText] = useState(true)
  const pending = useRef<UpdatePostTopicMutationVariables | null>(null)
  const topics = useQuery({
    queryKey: key,
    enabled: !!accountScope && !!community,
    queryFn: async ({ signal }) =>
      (await browserGraphQLRequest(ownPostTopics, { community }, { signal, accountScope }))
        .ownPostTopics,
  })
  const save = useMutation({
    mutationFn: async (request: Request) => {
      const prior = pending.current
      const same =
        prior &&
        Object.entries(request).every(([name, value]) => prior[name as keyof Request] === value)
      const variables = {
        ...request,
        commandId: same && prior ? prior.commandId : crypto.randomUUID(),
      }
      pending.current = variables
      const result = await browserGraphQLRequest(updatePostTopic, variables, { accountScope })
      if (!result.updatePostTopic) throw new Error('话题变更未确认')
      return result.updatePostTopic
    },
    onSuccess: async (_, request) => {
      pending.current = null
      if (request.action === 'SELECT') setKeyword('')
      await invalidatePrefix(client, key)
    },
    onError: async () => {
      await topics.refetch()
    },
  })

  if (!accountScope || !community) return null
  if (topics.isPending) return <p role='status'>读取话题订阅中</p>
  if (topics.isError) return <p role='alert'>当前无法读取话题订阅</p>

  const current = topics.data[0]
  const busy = save.isPending || topics.isFetching
  const change = (topic: Topic, action: Exclude<CommunitySubscriptionAction, 'SELECT'>) =>
    save.mutate({
      community,
      action,
      subscriptionId: topic.subscriptionId,
      conditionId: topic.conditionId,
      revision: topic.revision,
    })

  return (
    <section className={s.wrapper} aria-label='话题订阅'>
      <form
        className={s.wrapper}
        onSubmit={(event) => {
          event.preventDefault()
          if (busy || !keyword.trim() || topics.data.length >= 20) return
          save.mutate({
            community,
            action: 'SELECT',
            subscriptionId: current?.subscriptionId ?? '0',
            conditionId: '0',
            revision: current?.revision ?? 0,
            keyword: keyword.trim(),
            field: fullText ? 'FULL_TEXT' : 'TITLE',
          })
        }}
      >
        <label className={s.option}>
          关键词
          <input
            className={s.input}
            required
            maxLength={256}
            value={keyword}
            disabled={busy}
            onChange={(event) => setKeyword(event.target.value)}
          />
        </label>
        <label className={s.option}>
          <input
            type='checkbox'
            checked={fullText}
            disabled={busy}
            onChange={(event) => setFullText(event.target.checked)}
          />
          匹配帖子全文（取消勾选时仅匹配标题）
        </label>
        <button
          type='submit'
          className={s.submit}
          disabled={busy || !keyword.trim() || topics.data.length >= 20}
        >
          新建话题订阅
        </button>
      </form>
      {topics.data.length >= 20 && <p>已达每社区 20 条上限</p>}
      {save.isError && <p role='alert'>话题变更未确认，请核对条件和搜索可用状态</p>}
      {topics.data.map((topic) => (
        <div key={topic.conditionId} className={s.option}>
          <span className={s.keyword}>
            {topic.field === 'FULL_TEXT' ? '全文' : topic.field === 'TITLE' ? '标题' : '其他条件'}
            {' · '}
            {topic.keyword ?? topic.conditionId}
            {topic.paused && ' · 已暂停'}
          </span>
          <Button
            ghost
            disabled={busy}
            onClick={() => change(topic, topic.paused ? 'RESUME' : 'PAUSE')}
          >
            {topic.paused ? '恢复' : '暂停'}
          </Button>
          <Button
            ghost
            disabled={busy || (topic.paused && !topic.emailEnabled)}
            onClick={() => change(topic, topic.emailEnabled ? 'DISABLE_EMAIL' : 'ENABLE_EMAIL')}
          >
            {topic.emailEnabled ? '关闭邮件提醒' : '开启邮件提醒'}
          </Button>
          <Button ghost disabled={busy} onClick={() => change(topic, 'CANCEL')}>
            取消订阅
          </Button>
        </div>
      ))}
    </section>
  )
}
