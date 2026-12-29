import { annotationAuthorColor } from '@groupher/contracts/annotation-author'
import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query'

import { browserGraphQLRequest } from '~/graphql/client'
import { invalidateMatching, invalidatePrefix } from '~/query/invalidation'
import { commentKeys, viewerQueryKeys } from '~/query/key'
import { executeCommand } from '~/query/mutation/optimistic/execute'
import { moderateWidgetItem, postPageAnnotations, restoreWidgetReply } from '~/schemas/pages/post'
import useAccount from '~/stores/account/hooks'

type Props = { community: string; innerId: string }

export default function PageAnnotations({ community, innerId }: Props) {
  const { accountScope, loading } = useAccount()
  const { data } = useQuery({
    queryKey: viewerQueryKeys.pageAnnotations(accountScope ?? 'anonymous', community, innerId),
    queryFn: ({ signal }) =>
      browserGraphQLRequest(
        postPageAnnotations,
        { article: { community, innerId, thread: 'POST' }, community },
        { signal },
      ),
    enabled: !loading,
    gcTime: 0,
  })
  const client = useQueryClient()
  const restore = useMutation({
    mutationFn: (reply: string) =>
      executeCommand({
        variables: {
          comment: { article: { community, thread: 'POST' as const, innerId }, innerId: reply },
        },
        request: (variables) => browserGraphQLRequest(restoreWidgetReply, variables),
      }),
    onSuccess: async () => {
      await Promise.all([
        invalidatePrefix(
          client,
          viewerQueryKeys.pageAnnotations(accountScope ?? 'anonymous', community, innerId),
        ),
        invalidateMatching(client, (query) =>
          commentKeys.matchesArticle(query, community, 'POST', innerId),
        ),
      ])
    },
  })
  const items = data?.post?.widgetModerationItems ?? []
  const moderation = useMutation({
    mutationFn: (item: (typeof items)[number]) =>
      executeCommand({
        variables: {
          article: { community, thread: 'POST' as const, innerId },
          submissionId: item.submissionId,
          itemType: item.itemType,
          itemKey: item.itemKey,
          removed: !item.removed,
        },
        request: (variables) => browserGraphQLRequest(moderateWidgetItem, variables),
      }),
    onSuccess: async () => {
      await Promise.all([
        invalidatePrefix(
          client,
          viewerQueryKeys.pageAnnotations(accountScope ?? 'anonymous', community, innerId),
        ),
        invalidatePrefix(client, [
          ...viewerQueryKeys.all,
          accountScope ?? 'anonymous',
          'widget-source-summary',
          community,
          innerId,
        ]),
      ])
    },
  })
  const recoverable = data?.post?.recoverableWidgetReplies ?? []
  const annotations = data?.post?.pageAnnotations
  const attachments = data?.post?.submissionAttachments ?? []
  if (
    loading ||
    (!annotations?.length && !attachments.length && !recoverable.length && !items.length)
  )
    return null

  return (
    <>
      {items.length > 0 && (
        <details>
          <summary>管理标注与附件</summary>
          <ul>
            {items.map((item) => (
              <li key={JSON.stringify([item.submissionId, item.itemType, item.itemKey])}>
                <button
                  type='button'
                  disabled={moderation.isPending}
                  onClick={() => moderation.mutate(item)}
                >
                  {item.removed ? '恢复' : '移除'}
                  {item.itemType === 'ANNOTATION' ? '标注' : '附件'}「{item.label}」
                </button>
              </li>
            ))}
          </ul>
          {moderation.isError && <p role='alert'>操作失败，请刷新后重试。</p>}
        </details>
      )}
      {recoverable.length > 0 && (
        <section aria-label='回复管理'>
          {recoverable.map((reply) => (
            <button
              type='button'
              key={reply}
              disabled={restore.isPending}
              onClick={() => restore.mutate(reply)}
            >
              恢复已删除的回复 #{reply}
            </button>
          ))}
          {restore.isError && <p role='alert'>恢复失败，请刷新后重试。</p>}
        </section>
      )}
      {attachments.length > 0 && (
        <section aria-label='附件'>
          <ul>
            {attachments.map((file) => (
              <li key={file.downloadUrl}>
                <a download href={file.downloadUrl}>
                  {file.filename}
                </a>
              </li>
            ))}
          </ul>
        </section>
      )}
      {!!annotations?.length && (
        <details className='my-4'>
          <summary className='cursor-pointer'>页面标注（{annotations.length}）</summary>
          <ol className='list-decimal pl-6'>
            {annotations.map((annotation) => (
              <li key={JSON.stringify([annotation.commentInnerId, annotation.id])}>
                {annotation.publicAuthor && (
                  <span className='mr-2 inline-flex items-center gap-1'>
                    {annotation.publicAuthor.opaqueAuthorKey && (
                      <span
                        aria-hidden='true'
                        className='size-2 rounded-full'
                        style={{
                          backgroundColor: annotationAuthorColor(
                            annotation.publicAuthor.opaqueAuthorKey,
                          ),
                        }}
                      />
                    )}
                    {annotation.publicAuthor.number
                      ? `匿名 ${annotation.publicAuthor.number}`
                      : annotation.publicAuthor.nickname}
                  </span>
                )}
                {annotation.commentInnerId ? (
                  <a
                    href={`/${encodeURIComponent(community)}/post/${encodeURIComponent(innerId)}#comment-${encodeURIComponent(annotation.commentInnerId)}`}
                  >
                    {annotation.note}
                  </a>
                ) : (
                  annotation.note
                )}
                {annotation.hostUrl && (
                  <a
                    className='ml-2'
                    href={annotation.hostUrl}
                    target='_blank'
                    rel='noopener noreferrer'
                  >
                    在宿主页面定位
                  </a>
                )}
                {annotation.imageUrl && (
                  <a href={annotation.imageUrl} target='_blank' rel='noopener noreferrer'>
                    {annotation.thumbnailUrl ? (
                      <img
                        src={annotation.thumbnailUrl}
                        alt='查看标注原图'
                        loading='lazy'
                        className='max-w-40'
                      />
                    ) : (
                      '查看标注原图'
                    )}
                  </a>
                )}
              </li>
            ))}
          </ol>
        </details>
      )}
    </>
  )
}
