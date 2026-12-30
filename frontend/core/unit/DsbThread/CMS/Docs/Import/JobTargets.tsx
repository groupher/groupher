import { useState } from 'react'

import useTrans from '~/hooks/useTrans'
import { createCommandHandle } from '~/query/mutation/optimistic/execute'
import Button from '~/ui/Buttons/Button'
import useWorkspaceEditGuard from '~/unit/DsbThread/SideMenu/useWorkspaceEditGuard'

import { mapSource, retainedDecisions } from './mapping'
import PlanReview from './PlanReview'
import useSalon from './salon/job_targets'
import { sharedChoice, sharedPages } from './sharing'
import type {
  TReview,
  TImportDecision,
  TImportPlan,
  TImportTarget,
  TSourceCollection,
} from './spec'

type Props = {
  review?: TReview
  targets: TImportTarget[]
  sources: TSourceCollection[]
  plan: TImportPlan | null
  collectionId: string
  collections: readonly { id: string; title: string }[]
  busy: boolean
  onSave: (targets: TImportTarget[], decisions: TImportDecision[]) => void
  onConfirm?: () => void
}

export default function JobTargets({
  review,
  targets,
  sources,
  plan,
  collectionId,
  collections,
  busy,
  onSave,
  onConfirm,
}: Props) {
  const { t } = useTrans()
  const s = useSalon()
  const [draft, setDraft] = useState(targets)
  const [accepted, setAccepted] = useState(false)
  const [decisions, setDecisions] = useState(plan?.decisions ?? [])
  const changed = JSON.stringify(draft) !== JSON.stringify(targets)
  const shared = plan && !changed ? sharedPages(plan) : new Map()
  const pendingShare = Array.from(shared).some(
    ([key, pages]) => !sharedChoice(key, pages, decisions),
  )
  const dirty = changed || JSON.stringify(decisions) !== JSON.stringify(plan?.decisions ?? [])
  useWorkspaceEditGuard(dirty)
  const invalid = draft.some((target) => {
    const spec = target.newCollectionSpec
    if (!spec) return !collections.some(({ id }) => id === target.existingCollectionId)
    return !spec.name.trim() || !/^[a-z0-9]+(-[a-z0-9]+)*$/.test(spec.slug)
  })

  function select(source: TSourceCollection, destination: string) {
    const existing = draft.find(
      (item) =>
        item.existingCollectionId === destination ||
        item.newCollectionSpec?.requestKey === destination,
    )
    let target = existing
    if (destination === 'new') {
      const requestKey = createCommandHandle({ source: source.sourceCollectionKey }).commandId
      target = {
        targetKey: requestKey,
        sourceCollectionKeys: [],
        newCollectionSpec: { name: source.title, slug: source.slug, requestKey },
      }
    } else if (destination && !target) {
      target = {
        targetKey: destination,
        existingCollectionId: destination,
        sourceCollectionKeys: [],
      }
    }
    const next = mapSource(draft, source.sourceCollectionKey, target)
    setAccepted(false)
    setDraft(next)
    setDecisions(retainedDecisions(draft, next, decisions))
  }

  return (
    <div className={s.wrapper}>
      <h2>{t('dsb.doc.bulk_import.job.target')}</h2>
      {sources.map((source) => {
        const target = draft.find((item) =>
          item.sourceCollectionKeys.includes(source.sourceCollectionKey),
        )
        return (
          <label key={source.sourceCollectionKey} className={s.row}>
            {source.title}
            <select
              className={s.input}
              value={target?.existingCollectionId ?? target?.newCollectionSpec?.requestKey ?? ''}
              onChange={(event) => select(source, event.currentTarget.value)}
              disabled={busy}
            >
              <option value=''>{t('dsb.doc.bulk_import.job.skip')}</option>
              {collections.map((item) => (
                <option key={item.id} value={item.id}>
                  {item.title}
                  {item.id === collectionId ? ' · ' + t('dsb.doc.bulk_import.job.current') : ''}
                </option>
              ))}
              {draft.map(
                ({ newCollectionSpec: spec }) =>
                  spec && (
                    <option key={spec.requestKey} value={spec.requestKey}>
                      {spec.name}
                    </option>
                  ),
              )}
              <option value='new'>{t('dsb.doc.bulk_import.job.new')}</option>
            </select>
          </label>
        )
      })}
      {draft.map(
        ({ targetKey, newCollectionSpec: spec }) =>
          spec && (
            <div key={targetKey} className={s.row}>
              {(['name', 'slug'] as const).map((field) => (
                <label key={field} className='max-w-full min-w-0'>
                  {t(field === 'name' ? 'dsb.doc.collection.title' : 'dsb.doc.collection.slug')}
                  <input
                    className={s.input}
                    maxLength={field === 'name' ? 120 : 64}
                    value={spec[field]}
                    disabled={busy}
                    onChange={(event) => {
                      const value = event.currentTarget.value
                      setAccepted(false)
                      setDraft((current) =>
                        current.map((item) =>
                          item.targetKey === targetKey
                            ? { ...item, newCollectionSpec: { ...spec, [field]: value } }
                            : item,
                        ),
                      )
                      setDecisions((current) =>
                        current.filter((item) => item.targetKey !== targetKey),
                      )
                    }}
                  />
                </label>
              ))}
            </div>
          ),
      )}
      {plan && changed && <p>{t('dsb.doc.bulk_import.job.changed')}</p>}
      {plan && !changed && (
        <PlanReview
          review={review}
          plan={plan}
          shared={shared}
          titles={
            new Map(
              targets.map((target) => [
                target.targetKey,
                target.newCollectionSpec?.name ??
                  collections.find((item) => item.id === target.existingCollectionId)?.title ??
                  target.targetKey,
              ]),
            )
          }
          decisions={decisions}
          onChange={(next) => {
            setAccepted(false)
            setDecisions(next)
          }}
          busy={busy}
        />
      )}
      <Button
        disabled={busy || invalid || !draft.length || !dirty}
        onClick={() => onSave(draft, decisions)}
      >
        {plan &&
        !changed &&
        (plan.decisions.length > 0 ||
          decisions.some((item) =>
            ['skip', 'share', 'independentCopy', 'confirmMapping'].includes(item.action),
          ))
          ? t('dsb.doc.bulk_import.job.recompute')
          : t('dsb.doc.bulk_import.job.save')}
      </Button>
      {onConfirm &&
        plan &&
        !plan.conflicts.length &&
        !pendingShare &&
        !dirty &&
        !invalid &&
        draft.length > 0 && (
          <div className={s.wrapper}>
            <label className={s.row}>
              <input
                type='checkbox'
                checked={accepted}
                disabled={busy}
                onChange={(event) => setAccepted(event.currentTarget.checked)}
              />
              {t('dsb.doc.bulk_import.job.accept')}
            </label>
            <Button disabled={!accepted || busy} onClick={onConfirm}>
              {t('dsb.doc.bulk_import.job.confirm')}
            </Button>
          </div>
        )}
    </div>
  )
}
