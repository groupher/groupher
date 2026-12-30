'use client'

import { useState } from 'react'

import useTrans from '~/hooks/useTrans'
import Button from '~/ui/Buttons/Button'

import ArchiveStep from './ArchiveStep'
import { canConfirmJob } from './job'
import JobTargets from './JobTargets'
import RepoStep from './RepoStep'
import useSalon from './salon'
import SourceManager from './SourceManager'
import UnitProgress from './UnitProgress'
import useLogic from './useLogic'

type Props = {
  collectionId: string
  collections: readonly { id: string; title: string }[]
  jobId?: string
  onJobChange: (job?: string) => Promise<void>
}

const errorLabels = {
  import_execution_timeout: 'dsb.doc.bulk_import.job.executionTimeout',
  import_intent_conflict: 'dsb.doc.bulk_import.job.intentConflict',
  import_dispatch_unavailable: 'dsb.doc.bulk_import.job.serviceUnavailable',
  import_forbidden: 'dsb.doc.bulk_import.job.forbidden',
  import_attempt_unknown: 'dsb.doc.bulk_import.job.unknownAttempt',
  import_input_invalid: 'dsb.doc.bulk_import.job.invalidInput',
} as const

const statusLabels = {
  analyzing: 'dsb.doc.bulk_import.job.analyzing',
  reviewing: 'dsb.doc.bulk_import.job.reviewing',
  processing: 'dsb.doc.bulk_import.job.processing',
  applying: 'dsb.doc.bulk_import.job.applying',
  completed: 'dsb.doc.bulk_import.job.completed',
  failed: 'dsb.doc.bulk_import.job.failure',
  cancelled: 'dsb.doc.bulk_import.job.cancelled',
  expired: 'dsb.doc.bulk_import.job.expired',
} as const

export default function DocumentImport({ collectionId, collections, jobId, onJobChange }: Props) {
  const s = useSalon()
  const { t } = useTrans()
  const logic = useLogic(jobId, onJobChange)
  const [managing, setManaging] = useState(false)
  const [archive, setArchive] = useState(false)
  const [uploading, setUploading] = useState(false)
  const { job, busy } = logic
  const canRetry = job?.retryable && job.retryGeneration && job.actions.includes('retry')
  const errorCode = job?.errorCode
  const errorText =
    errorCode && Object.hasOwn(errorLabels, errorCode)
      ? t(errorLabels[errorCode as keyof typeof errorLabels])
      : errorCode
        ? t('dsb.doc.bulk_import.job.failed')
        : ''
  const status = job && statusLabels[job.status as keyof typeof statusLabels]

  return (
    <section className={s.wrapper}>
      <header className={s.intro}>
        <h1 className={s.title}>{t('dsb.doc.bulk_import.title')}</h1>
        <p className={s.description}>{t('dsb.doc.bulk_import.desc')}</p>
      </header>
      {!jobId ? (
        <>
          <div className={s.actions}>
            <Button
              ghost
              disabled={busy || uploading || managing || !archive}
              onClick={() => setArchive(false)}
            >
              GitHub
            </Button>
            <Button
              ghost
              disabled={busy || uploading || managing || archive}
              onClick={() => setArchive(true)}
            >
              {t('dsb.doc.bulk_import.job.archive')}
            </Button>
          </div>
          <button type='button' disabled={busy || uploading} onClick={() => setManaging(!managing)}>
            {t('dsb.doc.bulk_import.job.sources')}
          </button>
          {managing && <SourceManager onJobChange={onJobChange} />}
          <div hidden={!archive || managing}>
            <ArchiveStep
              start={logic.start}
              busy={busy}
              error={logic.error}
              onUploading={setUploading}
            />
          </div>
          <div hidden={archive || managing}>
            <RepoStep {...logic} />
          </div>
        </>
      ) : (
        <div className={s.failureCard}>
          <div role='status'>
            {logic.loading && t('dsb.doc.bulk_import.job.loading')}
            {status && t(status)}
          </div>
          {job && (
            <p>
              {t('dsb.doc.bulk_import.job.revision')} {job.planRevision}
            </p>
          )}
          {(logic.error || errorText) && (
            <p role='alert' className={s.error}>
              {logic.error || errorText}
              {!logic.error && errorCode === 'import_execution_timeout' && canRetry && (
                <span> {t('dsb.doc.bulk_import.job.timeoutRetry')}</span>
              )}
            </p>
          )}
          {job?.plan && job.progress.units && <UnitProgress job={job} collections={collections} />}
          {job && (job.actions.includes('selectTargets') || canConfirmJob(job)) && (
            <JobTargets
              key={`${job.jobId}:${job.planRevision}`}
              review={{
                jobId: job.jobId,
                planRevision: job.planRevision,
                expiresAt: job.expiresAt,
              }}
              targets={job.targets}
              sources={job.sourceCollections}
              plan={job.plan}
              collectionId={collectionId}
              collections={collections}
              busy={busy}
              onSave={logic.selectTargets}
              onConfirm={canConfirmJob(job) ? logic.confirm : undefined}
            />
          )}
          <div className={s.actions}>
            <Button ghost disabled={busy} onClick={logic.refresh}>
              {t('dsb.doc.bulk_import.job.refresh')}
            </Button>
            {job?.actions.includes('cancel') && (
              <Button ghost disabled={busy} onClick={logic.cancel}>
                {t('dsb.doc.bulk_import.job.cancel')}
              </Button>
            )}
            {canRetry && (
              <Button disabled={busy} onClick={logic.retry}>
                {t('dsb.doc.bulk_import.job.retry')}
              </Button>
            )}
            <Button ghost disabled={busy} onClick={logic.reset}>
              {t('dsb.doc.bulk_import.review.restart')}
            </Button>
          </div>
        </div>
      )}
    </section>
  )
}
