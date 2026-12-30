import { useEffect, useRef, useState, type FormEvent } from 'react'

import useTrans from '~/hooks/useTrans'
import useCommunity from '~/stores/community/hooks'
import Button from '~/ui/Buttons/Button'
import useWorkspaceEditGuard from '~/unit/DsbThread/SideMenu/useWorkspaceEditGuard'

import { uploadArchive, type ArchiveSource } from './archive'
import useSalon from './salon/repo_step'

type Props = {
  start: (source: ArchiveSource) => void
  busy: boolean
  error: string
  onUploading: (busy: boolean) => void
}

export default function ArchiveStep({ start, busy, error, onUploading }: Props) {
  const { t } = useTrans()
  const { ref } = useCommunity()
  const s = useSalon()
  const [sourceKey, setSourceKey] = useState('')
  const [file, setFile] = useState<File>()
  const [receipt, setReceipt] = useState<ArchiveSource>()
  const [uploading, setUploading] = useState(false)
  const [failed, setFailed] = useState(false)
  const request = useRef<AbortController | null>(null)
  useEffect(() => () => request.current?.abort(), [])
  useWorkspaceEditGuard(Boolean(sourceKey || file), uploading)

  async function submit(event: FormEvent) {
    event.preventDefault()
    if (!file || !sourceKey.trim() || request.current || busy) return
    if (receipt) {
      start(receipt)
      return
    }
    const controller = new AbortController()
    request.current = controller
    setFailed(false)
    setUploading(true)
    onUploading(true)
    try {
      const source = await uploadArchive(ref, sourceKey.trim(), file, controller.signal)
      if (controller.signal.aborted) return
      setReceipt(source)
      start(source)
    } catch {
      if (!controller.signal.aborted) setFailed(true)
    } finally {
      request.current = null
      setUploading(false)
      onUploading(false)
    }
  }

  return (
    <form className={s.wrapper} onSubmit={submit}>
      <label className={s.label} htmlFor='archive-key'>
        {t('dsb.doc.bulk_import.job.source_key')}
      </label>
      <input
        className={s.input}
        id='archive-key'
        required
        disabled={uploading || busy}
        value={sourceKey}
        onChange={(event) => {
          setSourceKey(event.currentTarget.value)
          setReceipt(undefined)
        }}
      />
      <label className={s.label} htmlFor='archive-file'>
        {t('dsb.doc.bulk_import.job.archive')} · 50 MiB
      </label>
      <input
        id='archive-file'
        type='file'
        accept='.zip,application/zip'
        required
        disabled={uploading || busy}
        onChange={(event) => {
          setFile(event.currentTarget.files?.[0])
          setReceipt(undefined)
        }}
      />
      {(failed || error) && (
        <p className={s.error} role='alert'>
          {failed ? t('dsb.doc.bulk_import.job.upload_error') : error}
        </p>
      )}
      <footer className={s.footer}>
        <Button type='submit' disabled={uploading || busy} loading={uploading || busy}>
          {t('dsb.doc.bulk_import.job.upload')}
        </Button>
      </footer>
    </form>
  )
}
