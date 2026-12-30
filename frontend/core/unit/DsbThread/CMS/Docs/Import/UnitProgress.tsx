import useTrans from '~/hooks/useTrans'

import useSalon from './salon/job_targets'
import type { TImportJob } from './spec'

type Props = {
  job: TImportJob
  collections: readonly { id: string; title: string }[]
}

export default function UnitProgress({ job, collections }: Props) {
  const { t } = useTrans()
  const s = useSalon()
  const names = new Map(
    job.targets.map((target) => [
      target.targetKey,
      target.newCollectionSpec?.name ??
        collections.find((item) => item.id === target.existingCollectionId)?.title ??
        target.targetKey,
    ]),
  )
  return (
    <div className={s.changes} role='status'>
      {job.plan?.units.map(({ unitId, targetKeys }) => {
        const counts = job.progress.units?.[unitId]
        if (!counts) return null
        return (
          <div key={unitId} className={s.wrapper}>
            <h3>
              {t('dsb.doc.bulk_import.job.unit')} ·{' '}
              {targetKeys.map((key) => names.get(key) ?? key).join(' / ')}
            </h3>
            <div className={s.item}>
              <span>
                {t('dsb.doc.bulk_import.job.ready')} {counts.ready} / {counts.total}
              </span>
              <span>
                {t('dsb.doc.bulk_import.job.pending')} {counts.pending}
              </span>
              <span>
                {t('dsb.doc.bulk_import.job.skipped')} {counts.skipped}
              </span>
              <span>
                {t('dsb.doc.bulk_import.job.failed_count')} {counts.failed}
              </span>
            </div>
          </div>
        )
      })}
    </div>
  )
}
