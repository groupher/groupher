import { useEffect, useRef, useState } from 'react'

import useWorkspaceEditGuard from '~/unit/DsbThread/SideMenu/useWorkspaceEditGuard'

import { downloadExport, ExportError, prepareExport, type Preview, type Selection } from './export'

/** Export credentials live only in the active selection, never in the query cache or URL. */
export default function useExport(community: string) {
  const [selection, setSelection] = useState<Selection>({
    community,
    collectionIds: [],
    scope: 'public',
    format: 'native',
    excludeExternal: false,
  })
  const [preview, setPreview] = useState<Preview>()
  const [accepted, setAccepted] = useState(false)
  const [error, setError] = useState('')
  const [busy, setBusy] = useState(false)
  const active = useRef<AbortController | null>(null)
  useWorkspaceEditGuard(false, busy)
  useEffect(() => () => active.current?.abort(), [])
  useEffect(() => {
    if (!preview?.token) return
    const timer = setTimeout(
      () => {
        setPreview(undefined)
        setAccepted(false)
        setError('export_expired')
      },
      Math.max(0, Date.parse(preview.expiresAt) - Date.now()),
    )
    return () => clearTimeout(timer)
  }, [preview])

  function update(patch: Partial<Selection>) {
    active.current?.abort()
    active.current = null
    setBusy(false)
    setPreview(undefined)
    setAccepted(false)
    setError('')
    setSelection((current) => ({ ...current, ...patch }))
  }

  async function submit(download: boolean) {
    if (active.current || (download && (!preview?.token || (preview.losses.length && !accepted)))) {
      return
    }
    const controller = new AbortController()
    active.current = controller
    setBusy(true)
    setError('')
    try {
      if (download && preview) {
        await downloadExport(community, preview, controller.signal)
      } else {
        setPreview(undefined)
        setAccepted(false)
        const result = await prepareExport(selection, controller.signal)
        if (!controller.signal.aborted) setPreview(result)
      }
    } catch (cause) {
      if (!controller.signal.aborted) {
        setPreview(undefined)
        setAccepted(false)
        setError(cause instanceof ExportError ? cause.message : 'export_unavailable')
      }
    } finally {
      if (active.current === controller) {
        active.current = null
        setBusy(false)
      }
    }
  }

  return { selection, update, preview, accepted, setAccepted, error, busy, submit }
}
