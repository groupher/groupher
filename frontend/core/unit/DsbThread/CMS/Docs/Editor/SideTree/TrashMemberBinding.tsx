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
import { Button } from '~/ui/Buttons'
import Modal from '~/ui/Modal'
import { hasDoc } from '~/unit/DocThread/helper'
import S from '~/unit/DsbThread/schema/docs'
import useWorkspaceEditGuard from '~/unit/DsbThread/SideMenu/useWorkspaceEditGuard'

import useSalon from './salon/mirror_page'
import type { TDocTreeTrashMember } from './spec'

type Props = {
  member: TDocTreeTrashMember
  community: string
  collectionId: string
  onUnbound: () => void
}

export default function TrashMemberBinding({ member, community, collectionId, onUnbound }: Props) {
  const { t } = useTrans()
  const s = useSalon()
  const { accountScope } = useAccount()
  const [open, setOpen] = useState(false)
  const [sourceInput, setSourceInput] = useState('')
  const [sourceCommunity, setSourceCommunity] = useState('')
  const [sourceCollectionId, setSourceCollectionId] = useState('')
  const source = useQuery({
    ...graphqlQueryOptions<DocsCollectionsQuery>(
      docsCollections,
      { community: sourceCommunity },
      { accountScope },
    ),
    enabled: open && !!accountScope && !!sourceCommunity,
    staleTime: 0,
  })
  const tree = useQuery({
    ...graphqlQueryOptions<TDocPublicTreeQuery>(
      docPublicTree,
      { community: sourceCommunity, collectionId: sourceCollectionId },
      { accountScope },
    ),
    enabled: open && !!accountScope && !!sourceCommunity && !!sourceCollectionId,
    staleTime: 0,
  })
  const collections = source.data?.docsCollections?.collections ?? []
  const eligible =
    member.canUnbind &&
    member.bindingActive &&
    member.deletionStatus === 'EFFECTIVE' &&
    member.removedFromPublic &&
    !!member.articleId &&
    !!member.bindingInstanceId
  const validSource =
    sourceCommunity !== community &&
    sourceInput.trim() === sourceCommunity &&
    collections.some((item) => item.id === sourceCollectionId) &&
    !source.isFetching &&
    !tree.isFetching &&
    !source.isError &&
    !tree.isError &&
    !!tree.data?.docPublicTree &&
    hasDoc(tree.data.docPublicTree, member.articleId)
  const unbind = useMutation({
    mutationFn: async () => {
      if (!eligible || !validSource) throw new Error('INVALID_DOCS_UNBIND')
      const result = await executeCommand({
        request: (variables) =>
          browserGraphQLRequest(S.unbindDocsPage, variables, {
            accountScope: accountScope ?? undefined,
          }),
        variables: {
          community,
          collectionId,
          articleId: member.articleId,
          bindingInstanceId: member.bindingInstanceId,
          sourceCommunity,
          sourceCollectionId,
        },
      })
      if (!result.unbindDocsPage?.done) throw new Error('DOCS_UNBIND_FAILED')
    },
    onSuccess: () => {
      setOpen(false)
      onUnbound()
    },
  })
  useWorkspaceEditGuard(false, unbind.isPending)

  if (!member.bindingActive) return <span> · {t('dsb.doc.unbind.history')}</span>

  const close = () => {
    if (unbind.isPending) return
    setOpen(false)
    setSourceInput('')
    setSourceCommunity('')
    setSourceCollectionId('')
    unbind.reset()
  }

  return (
    <>
      <Button ghost size='small' disabled={!eligible} onClick={() => setOpen(true)}>
        {t('dsb.doc.unbind.open')}
      </Button>
      {open && eligible && (
        <Modal show width='480px' compact showCloseBtn onClose={close}>
          <div className={s.wrapper}>
            <h2 className={s.title}>
              {member.title || member.articleId} · {community}
            </h2>
            <p className={s.message}>{t('dsb.doc.unbind.effect')}</p>
            <p className={s.message}>{t('dsb.doc.unbind.permission')}</p>
            <label className={s.field}>
              {t('dsb.doc.unbind.source')}
              <input
                className={s.input}
                value={sourceInput}
                disabled={unbind.isPending}
                onChange={(event) => {
                  setSourceInput(event.currentTarget.value)
                  setSourceCollectionId('')
                  unbind.reset()
                }}
              />
            </label>
            <Button
              size='small'
              disabled={unbind.isPending || !sourceInput.trim() || sourceInput.trim() === community}
              onClick={() => setSourceCommunity(sourceInput.trim())}
            >
              {t('dsb.doc.unbind.collection')}
            </Button>
            <select
              aria-label={t('dsb.doc.collection.label')}
              className={s.input}
              disabled={
                unbind.isPending || !collections.length || sourceInput.trim() !== sourceCommunity
              }
              value={sourceCollectionId}
              onChange={(event) => {
                setSourceCollectionId(event.currentTarget.value)
                unbind.reset()
              }}
            >
              <option value=''>{t('dsb.doc.unbind.collection')}</option>
              {collections.map((item) => (
                <option key={item.id} value={item.id}>
                  {item.title} ({item.slug})
                </option>
              ))}
            </select>
            {(unbind.isError ||
              source.isError ||
              tree.isError ||
              (sourceCollectionId && !tree.isFetching && !validSource)) && (
              <p role='alert' className={s.error}>
                {t('dsb.doc.unbind.failed')}
              </p>
            )}
            <div className={s.footer}>
              <Button ghost size='small' onClick={close} disabled={unbind.isPending}>
                {t('dsb.doc.unbind.keep')}
              </Button>
              <Button
                size='small'
                onClick={() => unbind.mutate()}
                disabled={!validSource || unbind.isPending}
              >
                {t('dsb.doc.unbind.confirm')}
              </Button>
            </div>
          </div>
        </Modal>
      )}
    </>
  )
}
