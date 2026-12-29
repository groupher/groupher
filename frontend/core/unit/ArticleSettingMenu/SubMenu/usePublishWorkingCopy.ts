import type { VariablesOf } from '@graphql-typed-document-node/core'
import { useMutation, useQueryClient } from '@tanstack/react-query'
import { useRef } from 'react'

import { browserGraphQLRequest } from '~/graphql/client'
import type { TArticlePath } from '~/query/articlePath'
import { invalidate, invalidatePrefix, QueryInvalidation } from '~/query/invalidation'
import { viewerQueryKeys } from '~/query/key'
import { createCommandHandle, executeCommand } from '~/query/mutation/optimistic/execute'
import { toast } from '~/ui/Toaster'

import S from '../schema'

type Input = Omit<VariablesOf<typeof S.publishArticle>, 'commandId'>

/** 发布工作副本，相同输入重试时复用命令 ID，确认成功后刷新文章和标注缓存。 */
export default function usePublishWorkingCopy(accountScope: string | null, path: TArticlePath) {
  const client = useQueryClient()
  const pending = useRef<{ identity: string; commandId: string } | null>(null)

  return useMutation({
    retry: false,
    mutationFn: async (input: Input) => {
      if (!accountScope) throw new Error('请先登录')
      const identity = JSON.stringify([accountScope, input])
      if (pending.current?.identity !== identity) {
        pending.current = { identity, commandId: createCommandHandle(input).commandId }
      }
      const result = await executeCommand({
        request: (variables) =>
          browserGraphQLRequest(S.publishArticle, variables, { accountScope }),
        variables: input,
        commandId: pending.current.commandId,
      })
      if (!result.publishArticle) throw new Error('发布结果尚未确认，请重试')
      pending.current = null
      return result.publishArticle
    },
    onError: async (_error, { articleId }) => {
      await invalidatePrefix(
        client,
        viewerQueryKeys.articleWorkingCopiesPrefix(accountScope || 'anonymous', String(articleId)),
      )
    },
    onSuccess: async (_snapshot, { articleId, community }) => {
      toast('修改已发布')
      const viewer = accountScope || 'anonymous'
      await Promise.all([
        invalidate(client, [
          QueryInvalidation.article.content(path),
          QueryInvalidation.article.lists({ community, thread: path.thread }),
        ]),
        invalidatePrefix(
          client,
          viewerQueryKeys.articleWorkingCopiesPrefix(viewer, String(articleId)),
        ),
        invalidatePrefix(
          client,
          viewerQueryKeys.pageAnnotations(viewer, community, String(path.innerId)),
        ),
        invalidatePrefix(client, [
          ...viewerQueryKeys.all,
          viewer,
          'widget-source-summary',
          community,
          path.innerId,
        ]),
      ])
    },
  })
}
