import { infiniteQueryOptions, queryOptions, type QueryClient } from '@tanstack/react-query'

import { graphql } from '~/graphql/authoring'
import { browserGraphQLRequest } from '~/graphql/client'

import { invalidatePrefix } from './invalidation/executor'
import { viewerQueryKeys } from './key'

const viewerMailbox = graphql(`
  query ViewerMailbox {
    me {
      mailbox {
        isEmpty
        unreadTotalCount
        unreadMentionsCount
        unreadNotificationsCount
      }
    }
  }
`)

const pagedNotifications = graphql(`
  query PagedNotifications($pagi: PagiInput!) {
    pagedNotifications(pagi: $pagi) {
      pending
      continuation
      entries {
        id
        activityType
        activityAt
        actorCount
        read
        readRef
      }
    }
  }
`)

const pagedMentions = graphql(`
  query PagedMentions($pagi: PagiInput!) {
    pagedMentions(pagi: $pagi) {
      pending
      continuation
      entries {
        id
        activityType
        activityAt
        actorCount
        read
        readRef
      }
    }
  }
`)

const mailboxDetail = graphql(`
  query MailboxDetail($id: ID!) {
    mailboxDetail(id: $id) {
      id
      actor {
        nickname
        login
        avatar
      }
      activityType
      activityAt
      actorCount
      read
      requestStatus
      title
      url
    }
  }
`)

const markRead = graphql(`
  mutation MarkRead($reference: String!) {
    markRead(reference: $reference) {
      state
      affectedCount
    }
  }
`)

const markReadAll = graphql(`
  mutation MarkReadAll($type: MailboxType!, $operationRef: String!) {
    markReadAll(type: $type, operationRef: $operationRef) {
      state
      affectedCount
    }
  }
`)

const directPreferences = graphql(`
  query DirectPreferences {
    directPreferences {
      enabled
      generation
    }
  }
`)

const updateDirectPreferences = graphql(`
  mutation UpdateDirectPreferences($enabled: Boolean!, $generation: Int!, $commandId: ID!) {
    updateDirectPreferences(enabled: $enabled, generation: $generation, commandId: $commandId) {
      enabled
      generation
    }
  }
`)

const emailPreferences = graphql(`
  query EmailPreferences {
    emailPreferences {
      verified
      enabled
      revision
    }
  }
`)

const requestEmailVerification = graphql(`
  mutation RequestEmailVerification {
    requestEmailVerification {
      requested
    }
  }
`)

const confirmEmailVerification = graphql(`
  mutation ConfirmEmailVerification($token: String!) {
    confirmEmailVerification(token: $token) {
      verified
      enabled
      revision
    }
  }
`)

const updateEmailPreferences = graphql(`
  mutation UpdateEmailPreferences($enabled: Boolean!, $revision: Int!) {
    updateEmailPreferences(enabled: $enabled, revision: $revision) {
      verified
      enabled
      revision
    }
  }
`)

type Stream = 'MENTION' | 'NOTIFICATION'

/** 构建当前登录会话的收件箱缓存前缀。 */
export const inboxKey = (accountScope: string) =>
  [...viewerQueryKeys.all, accountScope, 'inbox'] as const

/** 读取当前会话的未读摘要。 */
export const inboxSummary = (accountScope: string) =>
  queryOptions({
    queryKey: [...inboxKey(accountScope), 'summary'],
    staleTime: 0,
    gcTime: 0,
    refetchOnMount: 'always',
    refetchOnWindowFocus: 'always',
    refetchOnReconnect: 'always',
    refetchInterval: 30_000,
    queryFn: async ({ signal }) => {
      const { me } = await browserGraphQLRequest(viewerMailbox, {}, { signal, accountScope })
      if (!me?.mailbox) throw new Error('Inbox unavailable')
      return me.mailbox
    },
  })

/** 展开时重新核验本人当前权限，关闭后立即释放详情。 */
export const inboxDetail = (accountScope: string, id: string) =>
  queryOptions({
    queryKey: [...inboxKey(accountScope), 'detail', id],
    staleTime: 0,
    gcTime: 0,
    retry: false,
    refetchOnMount: 'always',
    refetchOnWindowFocus: 'always',
    refetchOnReconnect: 'always',
    refetchInterval: 30_000,
    queryFn: async ({ signal }) => {
      try {
        const { mailboxDetail: detail } = await browserGraphQLRequest(
          mailboxDetail,
          { id },
          { signal, accountScope },
        )
        return detail?.id === id ? detail : null
      } catch {
        // 覆盖上次的授权结果，避免错误状态保留旧标题和定位。
        return null
      }
    },
  })

/** 按分类加载收件箱，沿用服务端续查游标。 */
export const inboxPage = (accountScope: string, stream: Stream, first: number) =>
  infiniteQueryOptions({
    queryKey: [...inboxKey(accountScope), stream, first],
    initialPageParam: null as string | null,
    staleTime: 0,
    gcTime: 0,
    refetchOnMount: 'always',
    refetchOnWindowFocus: 'always',
    refetchOnReconnect: 'always',
    refetchInterval: 30_000,
    queryFn: async ({ pageParam, signal }) => {
      const variables = { pagi: { cursor: { first, after: pageParam } } }
      const options = { accountScope, signal }
      const page =
        stream === 'MENTION'
          ? (await browserGraphQLRequest(pagedMentions, variables, options)).pagedMentions
          : (await browserGraphQLRequest(pagedNotifications, variables, options)).pagedNotifications
      if (!page || (page.pending && !page.continuation)) throw new Error('Inbox unavailable')
      return page
    },
    getNextPageParam: (page) => page.continuation ?? undefined,
  })

/** 撤权或扫描过期后，丢弃旧页面与旧引用，再从第一页开始。 */
export const resetInbox = (client: QueryClient, accountScope: string) =>
  client.resetQueries({ queryKey: inboxKey(accountScope) })

/** 确认原阅读引用并刷新当前会话的收件箱。 */
export const confirmInbox = async (
  client: QueryClient,
  accountScope: string,
  reference: string,
  signal?: AbortSignal,
) => {
  const result = await browserGraphQLRequest(markRead, { reference }, { accountScope, signal })
  if (!result.markRead) throw new Error('Inbox confirmation unavailable')
  await invalidatePrefix(client, inboxKey(accountScope))
  return result.markRead
}

/** 使用同一操作编号发起或续作分类标读。 */
export const confirmInboxStream = async (
  client: QueryClient,
  accountScope: string,
  type: Stream,
  operationRef: string,
  signal?: AbortSignal,
) => {
  const result = await browserGraphQLRequest(
    markReadAll,
    { type, operationRef },
    { accountScope, signal },
  )
  if (!result.markReadAll) throw new Error('Inbox confirmation unavailable')

  if (result.markReadAll.state === 'PARTIAL') {
    await resetInbox(client, accountScope)
  } else {
    await invalidatePrefix(client, inboxKey(accountScope))
  }

  return result.markReadAll
}

/** 本人站内偏好与收件箱一同失效，重新打开时读取当前代次。 */
export const directSettings = (accountScope: string) =>
  queryOptions({
    queryKey: [...inboxKey(accountScope), 'direct'],
    gcTime: 0,
    staleTime: 0,
    retry: false,
    refetchOnMount: 'always',
    queryFn: async ({ signal }) => {
      const result = await browserGraphQLRequest(directPreferences, {}, { signal, accountScope })
      if (!result.directPreferences) throw new Error('Preferences unavailable')
      return result.directPreferences
    },
  })

/** 重试保留原命令参数，回执仅确认写入，当前状态由重新读取决定。 */
export const saveDirectSettings = async (
  account: AccountRequest,
  input: { enabled: boolean; generation: number; commandId: string },
) => {
  const result = await browserGraphQLRequest(updateDirectPreferences, input, account)
  if (!result.updateDirectPreferences) throw new Error('Preferences unavailable')
}

/** 邮件验证与授权独立于站内偏好。 */
export const emailSettings = (accountScope: string) =>
  queryOptions({
    queryKey: [...inboxKey(accountScope), 'email'],
    gcTime: 0,
    staleTime: 0,
    retry: false,
    refetchOnMount: 'always',
    queryFn: async ({ signal }) => {
      const result = await browserGraphQLRequest(emailPreferences, {}, { signal, accountScope })
      if (!result.emailPreferences) throw new Error('Email preferences unavailable')
      return result.emailPreferences
    },
  })

type AccountRequest = { accountScope: string; signal: AbortSignal }

/** 仅在本人主动请求时发起验证。 */
export const requestVerification = async (account: AccountRequest) => {
  const result = await browserGraphQLRequest(requestEmailVerification, {}, account)
  if (!result.requestEmailVerification?.requested) throw new Error('Verification unavailable')
}

/** 验证成功后仍需本人另行启用邮件通知。 */
export const confirmVerification = async (account: AccountRequest, token: string) => {
  const result = await browserGraphQLRequest(confirmEmailVerification, { token }, account)
  if (!result.confirmEmailVerification?.verified) throw new Error('Verification unavailable')
}

/** 只提交已读取的邮件偏好版本。 */
export const saveEmailSettings = async (
  account: AccountRequest,
  input: { enabled: boolean; revision: number },
) => {
  const result = await browserGraphQLRequest(updateEmailPreferences, input, account)
  if (!result.updateEmailPreferences) throw new Error('Email preferences unavailable')
}
