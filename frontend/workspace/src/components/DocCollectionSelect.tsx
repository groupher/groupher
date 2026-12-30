import { GATE_ACTION } from '@groupher/contracts/gate'
import { useLocation, useNavigate } from '@tanstack/react-router'
import { useState } from 'react'

import useGate from '~/hooks/useGate'
import useTrans from '~/hooks/useTrans'
import useCommunity from '~/stores/community/hooks'
import { useDsbShellSession } from '~/stores/dsbShell/hooks'

import DocCollectionManagement from './DocCollectionManagement'

type Collection = { id: string; slug: string; title: string }
type Props = {
  slug: string
  collectionId: string
  defaultCollectionId: string
  collections: readonly Collection[]
}

export default function DocCollectionSelect({
  slug,
  collectionId,
  defaultCollectionId,
  collections,
}: Props) {
  const { t } = useTrans()
  const { pathname } = useLocation()
  const navigate = useNavigate()
  const { slug: community, ref } = useCommunity()
  const { demoMode } = useDsbShellSession()
  const gate = useGate({ community: { slug: community, ref: ref ?? '' } })
  const canManage =
    !demoMode &&
    !gate.loading &&
    !gate.error &&
    gate.can(GATE_ACTION.DOC_QUEUE_CONFIGURE, { scope: 'community', community })
  const [created, setCreated] = useState<Collection[]>([])
  const [chosenDefault, setChosenDefault] = useState<string>()
  const options = [
    ...collections,
    ...created.filter((item) => !collections.some(({ id }) => id === item.id)),
  ]
  const section = pathname.split('/').at(-1)
  if (section !== 'editor' && section !== 'cover' && section !== 'import') return null
  if (options.length < 2 && !canManage) return null

  return (
    <div className='mb-3 flex flex-wrap items-center gap-2'>
      <select
        aria-label={t('dsb.doc.collection.label')}
        className='max-w-full rounded-md px-2 py-1 text-sm'
        value={slug}
        disabled={options.length < 2}
        onChange={(event) => {
          const collection = event.currentTarget.value
          void navigate({
            to: pathname,
            search: (previous) => ({
              lang: previous.lang,
              mode: previous.mode,
              collection,
              job: section === 'import' ? previous.job : undefined,
            }),
          })
        }}
      >
        {options.map((item) => (
          <option key={item.id} value={item.slug}>
            {item.title}
          </option>
        ))}
      </select>
      {canManage && (
        <DocCollectionManagement
          community={community}
          collectionId={collectionId}
          isDefault={collectionId === (chosenDefault ?? defaultCollectionId)}
          onCreated={(item) => setCreated((previous) => [...previous, item])}
          onDefaultChanged={setChosenDefault}
        />
      )}
    </div>
  )
}
