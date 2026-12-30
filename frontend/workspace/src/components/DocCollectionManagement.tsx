import { useMutation } from '@tanstack/react-query'
import { useState, type SubmitEvent } from 'react'

import { browserGraphQLRequest } from '~/graphql/client'
import useTrans from '~/hooks/useTrans'
import { executeCommand } from '~/query/mutation/optimistic/execute'
import {
  createDocsCollection,
  setDefaultDocsCollection,
} from '~/schemas/pages/docCollectionManagement'
import useAccount from '~/stores/account/hooks'

type Props = {
  community: string
  collectionId: string
  isDefault: boolean
  onCreated: (collection: { id: string; slug: string; title: string }) => void
  onDefaultChanged: (id: string) => void
}

export default function DocCollectionManagement({
  community,
  collectionId,
  isDefault,
  onCreated,
  onDefaultChanged,
}: Props) {
  const { t } = useTrans()
  const { accountScope } = useAccount()
  const [creating, setCreating] = useState(false)
  const create = useMutation({
    mutationFn: async ({ title, slug }: { title: string; slug: string }) => {
      const result = await executeCommand({
        request: (variables) =>
          browserGraphQLRequest(createDocsCollection, variables, {
            accountScope: accountScope ?? undefined,
          }),
        variables: { community, title, slug },
      })
      if (!result.createDocsCollection) throw new Error('DOCS_COLLECTION_CREATE_FAILED')
      return result.createDocsCollection
    },
    onSuccess: (collection) => {
      onCreated(collection)
      setCreating(false)
    },
  })
  const setDefault = useMutation({
    mutationFn: async () => {
      const result = await executeCommand({
        request: (variables) =>
          browserGraphQLRequest(setDefaultDocsCollection, variables, {
            accountScope: accountScope ?? undefined,
          }),
        variables: { community, collectionId },
      })
      if (!result.setDefaultDocsCollection) throw new Error('DOCS_COLLECTION_DEFAULT_FAILED')
      return result.setDefaultDocsCollection.id
    },
    onSuccess: onDefaultChanged,
  })

  function submit(event: SubmitEvent<HTMLFormElement>) {
    event.preventDefault()
    const data = new FormData(event.currentTarget)
    const title = String(data.get('title')).trim()
    const slug = String(data.get('slug')).trim()
    create.mutate({ title, slug })
  }

  return (
    <>
      {isDefault ? (
        <span className='text-sm'>{t('dsb.doc.collection.default')}</span>
      ) : (
        <button type='button' disabled={setDefault.isPending} onClick={() => setDefault.mutate()}>
          {t('dsb.doc.collection.set_default')}
        </button>
      )}
      {creating ? (
        <form className='flex flex-wrap items-center gap-2' onSubmit={submit}>
          <label>
            {t('dsb.doc.collection.title')}
            <input
              name='title'
              required
              maxLength={120}
              pattern='.*\S.*'
              className='ml-2 rounded-md border px-2 py-1'
            />
          </label>
          <label>
            {t('dsb.doc.collection.slug')}
            <input
              name='slug'
              required
              maxLength={64}
              pattern='[a-z0-9]+(-[a-z0-9]+)*'
              className='ml-2 rounded-md border px-2 py-1'
            />
          </label>
          <button type='submit' disabled={create.isPending}>
            {t('dsb.doc.collection.create')}
          </button>
          <button
            type='button'
            disabled={create.isPending}
            onClick={() => {
              create.reset()
              setCreating(false)
            }}
          >
            {t('dsb.doc.tabs.cancel')}
          </button>
        </form>
      ) : (
        <button type='button' onClick={() => setCreating(true)}>
          {t('dsb.doc.collection.create')}
        </button>
      )}
      {(create.isError || setDefault.isError) && (
        <span role='alert'>{t('dsb.doc.collection.failed')}</span>
      )}
    </>
  )
}
