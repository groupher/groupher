import { useMutation, useQuery } from '@tanstack/react-query'
import { useState } from 'react'

import { browserGraphQLRequest } from '~/graphql/client'
import type { DocsCollectionsQuery } from '~/graphql/generated/graphql'
import useTrans from '~/hooks/useTrans'
import { graphqlQueryOptions } from '~/query'
import { executeCommand } from '~/query/mutation/optimistic/execute'
import { docsCollections, docPublicTree } from '~/schemas/pages/doc'
import type { TDocPublicTreeQuery } from '~/spec'
import useAccount from '~/stores/account/hooks'
import useCommunity from '~/stores/community/hooks'
import { Button } from '~/ui/Buttons'
import Modal from '~/ui/Modal'
import { toast } from '~/ui/Toaster'
import { flattenTreeTocItems } from '~/unit/DocThread/TreeToc/helper'
import S from '~/unit/DsbThread/schema/docs'
import useWorkspaceEditGuard from '~/unit/DsbThread/SideMenu/useWorkspaceEditGuard'

import useCollectionId from '../collection'
import { reloadDocsPublishQueue } from '../helper'
import { isLocalId } from './helper'
import useSalon from './salon/mirror_page'
import type { TSideTreeGroup } from './spec'
import useMirrorLabels from './useMirrorLabels'

type Props = {
  group: TSideTreeGroup
  treeRevision: number | null
  onClose: () => void
  onCreated: () => void
}

export default function MirrorPageModal({ group, treeRevision, onClose, onCreated }: Props) {
  const s = useSalon()
  const labels = useMirrorLabels()
  const { t } = useTrans()
  const { accountScope } = useAccount()
  const { slug: community } = useCommunity()
  const collectionId = useCollectionId()
  const [sourceInput, setSourceInput] = useState(community)
  const [sourceCommunity, setSourceCommunity] = useState(community)
  const [sourceCollectionId, setSourceCollectionId] = useState('')
  const [articleId, setArticleId] = useState('')
  const target = useQuery(
    graphqlQueryOptions<DocsCollectionsQuery>(docsCollections, { community }, { accountScope }),
  )
  const source = useQuery({
    ...graphqlQueryOptions<DocsCollectionsQuery>(
      docsCollections,
      { community: sourceCommunity },
      { accountScope },
    ),
    enabled: !!accountScope && !!sourceCommunity,
  })
  const tree = useQuery({
    ...graphqlQueryOptions<TDocPublicTreeQuery>(
      docPublicTree,
      { community: sourceCommunity, collectionId: sourceCollectionId },
      { accountScope },
    ),
    enabled: !!accountScope && !!sourceCommunity && !!sourceCollectionId,
  })
  const destination = target.data?.docsCollections?.collections.find(
    (item) => item.id === collectionId,
  )
  const collections = source.data?.docsCollections?.collections ?? []
  const pages = (tree.data?.docPublicTree?.tabs ?? []).flatMap((tab) =>
    flattenTreeTocItems(tab.groups).filter(
      (item) => item.docId && item.type.toLowerCase() === 'page',
    ),
  )
  const ready = treeRevision !== null && !isLocalId(group.id)
  const validSource =
    sourceInput.trim() === sourceCommunity &&
    collections.some((item) => item.id === sourceCollectionId) &&
    pages.some((item) => item.docId === articleId)
  const mirror = useMutation({
    mutationFn: async () => {
      if (!ready || !destination || !validSource) {
        throw new Error('INVALID_MIRROR_TARGET')
      }
      const result = await executeCommand({
        request: (variables) =>
          browserGraphQLRequest(S.mirrorDocsPage, variables, {
            accountScope: accountScope ?? undefined,
          }),
        variables: {
          community,
          collectionId,
          treeRevision,
          articleId,
          sourceCommunity,
          sourceCollectionId,
          parentNodeId: group.id,
        },
      })
      if (!result.mirrorDocsPage) throw new Error('MIRROR_CREATE_FAILED')
    },
    onSuccess: () => {
      onCreated()
      reloadDocsPublishQueue()
      toast(labels.created)
      onClose()
    },
  })
  useWorkspaceEditGuard(false, mirror.isPending)

  return (
    <Modal show width='480px' compact showCloseBtn onClose={() => !mirror.isPending && onClose()}>
      <div className={s.wrapper}>
        <h2 className={s.title}>{labels.action}</h2>
        <p className={s.message}>
          {labels.target} · {community} / {destination?.title} / {group.title}
        </p>
        <label className={s.field}>
          {labels.source}
          <input
            className={s.input}
            value={sourceInput}
            disabled={mirror.isPending}
            onChange={(event) => setSourceInput(event.currentTarget.value)}
          />
        </label>
        <Button
          size='small'
          disabled={mirror.isPending || !sourceInput.trim()}
          onClick={() => {
            setSourceCommunity(sourceInput.trim())
            setSourceCollectionId('')
            setArticleId('')
            mirror.reset()
          }}
        >
          {labels.find}
        </Button>
        <label className={s.field}>
          {labels.collection}
          <select
            className={s.input}
            value={sourceCollectionId}
            disabled={
              mirror.isPending || !collections.length || sourceInput.trim() !== sourceCommunity
            }
            onChange={(event) => {
              setSourceCollectionId(event.currentTarget.value)
              setArticleId('')
              mirror.reset()
            }}
          >
            <option value=''>{labels.choose}</option>
            {collections.map((item) => (
              <option key={item.id} value={item.id}>
                {item.title} ({item.slug})
              </option>
            ))}
          </select>
        </label>
        <label className={s.field}>
          {labels.page}
          <select
            className={s.input}
            value={articleId}
            disabled={mirror.isPending || !pages.length || sourceInput.trim() !== sourceCommunity}
            onChange={(event) => {
              setArticleId(event.currentTarget.value)
              mirror.reset()
            }}
          >
            <option value=''>{labels.choose}</option>
            {pages.map((item) => (
              <option key={item.id} value={item.docId ?? ''}>
                {item.groupTitle} / {item.title}
              </option>
            ))}
          </select>
        </label>
        {tree.isSuccess && !pages.length && <p className={s.message}>{labels.empty}</p>}
        <p className={s.message}>{labels.reuse}</p>
        <p className={s.message}>{labels.audience}</p>
        {!ready && (
          <p role='alert' className={s.error}>
            {labels.pending}
          </p>
        )}
        {(target.isError || source.isError || tree.isError) && (
          <p role='alert' className={s.error}>
            {labels.unavailable}
          </p>
        )}
        {mirror.isError && (
          <p role='alert' className={s.error}>
            {labels.failed}
          </p>
        )}
        <div className={s.footer}>
          <Button size='small' ghost noBorder disabled={mirror.isPending} onClick={onClose}>
            {t('dsb.doc.queue.cancel')}
          </Button>
          <Button
            size='small'
            disabled={!ready || !destination || !validSource || mirror.isPending}
            onClick={() => mirror.mutate()}
          >
            {labels.action}
          </Button>
        </div>
      </div>
    </Modal>
  )
}
