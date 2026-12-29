import type { TAnnotationRegion, TWidgetItemEdit } from '@groupher/contracts/content-publish'
import { useQuery } from '@tanstack/react-query'
import { useEffect, useRef, useState } from 'react'

import { browserGraphQLRequest } from '~/graphql/client'
import type { WidgetEditorTarget } from '~/lib/graphql/generated/graphql'
import useAccount from '~/stores/account/hooks'

import { createWidgetEditUpload, widgetEditorItems } from './schema'
import type { TWidgetItemChanges } from './useChanges'

const fields = { x: '左边距', y: '上边距', width: '宽度', height: '高度' } as const

async function thumbnail(file: File): Promise<File> {
  const image = await createImageBitmap(file)
  try {
    const scale = Math.min(1, 192 / Math.max(image.width, image.height))
    const canvas = document.createElement('canvas')
    canvas.width = Math.max(1, Math.round(image.width * scale))
    canvas.height = Math.max(1, Math.round(image.height * scale))
    const context = canvas.getContext('2d')
    if (!context) throw new Error('无法生成缩略图')
    context.drawImage(image, 0, 0, canvas.width, canvas.height)
    const blob = await new Promise<Blob | null>((resolve) => canvas.toBlob(resolve, 'image/png'))
    if (!blob) throw new Error('无法生成缩略图')
    return new File([blob], 'thumbnail.png', { type: 'image/png' })
  } finally {
    image.close()
  }
}

export default function WidgetItemEditor({
  target,
  changes,
  disabled,
}: {
  target: WidgetEditorTarget
  changes: TWidgetItemChanges
  disabled?: boolean
}) {
  const { accountScope } = useAccount()
  const [open, setOpen] = useState(false)
  const [error, setError] = useState('')
  const mounted = useRef(false)
  useEffect(() => {
    mounted.current = true
    return () => {
      mounted.current = false
    }
  }, [])
  const { data, isFetching, isError } = useQuery({
    queryKey: ['widget-editor-items', accountScope, target, changes.commandId],
    queryFn: ({ signal }) => browserGraphQLRequest(widgetEditorItems, { target }, { signal }),
    enabled: open && !!accountScope,
    gcTime: 0,
  })
  const upload = async (item: Pick<TWidgetItemEdit, 'id' | 'itemType'>, file?: File) => {
    if (!file) return
    changes.setBusy(true)
    setError('')
    try {
      const { uploadCommunityAsset } =
        await import('~/unit/DsbThread/AssetsHub/uploadCommunityAsset')
      const push = async (file: File) =>
        (
          await uploadCommunityAsset({
            community: target.article.community,
            file,
            thread: 'POST',
            issueIntent: async (input) =>
              (
                await browserGraphQLRequest(createWidgetEditUpload, {
                  ...item,
                  target,
                  commandId: changes.commandId,
                  file: input,
                })
              ).createWidgetEditUpload,
          })
        ).uploadRef
      const refs =
        item.itemType === 'ANNOTATION'
          ? await Promise.all([push(file), thumbnail(file).then(push)])
          : [await push(file)]
      if (mounted.current)
        changes.patch({
          ...item,
          uploadRef: refs[0],
          ...(refs[1] && { thumbnailUploadRef: refs[1] }),
        })
    } catch {
      if (mounted.current) setError('文件上传失败，请重新选择文件。')
    } finally {
      if (mounted.current) changes.setBusy(false)
    }
  }
  return (
    <details onToggle={(event) => setOpen(event.currentTarget.open)}>
      <summary>编辑标注与附件</summary>
      {isFetching && <p>正在读取条目…</p>}
      {isError && <p role='alert'>无法读取条目</p>}
      {error && <p role='alert'>{error}</p>}
      {data?.widgetEditorItems.length === 0 && <p>没有可编辑的条目</p>}
      {data?.widgetEditorItems.map((row) => {
        const item = { id: row.id, itemType: row.itemType }
        const edited = changes.edits.find((e) => e.id === row.id && e.itemType === row.itemType)
        const region = edited?.region ?? (row.region as TAnnotationRegion | null)
        return (
          <fieldset key={JSON.stringify(item)} disabled={disabled || changes.busy} className='my-2'>
            <legend>{row.label}</legend>
            {!edited?.remove && (
              <>
                {region &&
                  (Object.keys(fields) as (keyof TAnnotationRegion)[]).map((name) => (
                    <label key={name}>
                      {fields[name]}（%）
                      <input
                        type='number'
                        min={name === 'x' || name === 'y' ? 0 : 0.01}
                        max={100}
                        step='any'
                        value={Number((region[name] * 100).toFixed(4))}
                        onChange={(e) => {
                          if (Number.isFinite(e.target.valueAsNumber))
                            changes.patch({
                              ...item,
                              region: { ...region, [name]: e.target.valueAsNumber / 100 },
                            })
                        }}
                      />
                    </label>
                  ))}
                <label>
                  {row.itemType === 'ANNOTATION' ? '替换截图' : '替换附件'}
                  <input
                    type='file'
                    accept={
                      row.itemType === 'ANNOTATION' ? 'image/png,image/jpeg,image/webp' : undefined
                    }
                    onChange={(e) => {
                      const file = e.target.files?.[0]
                      e.target.value = ''
                      void upload(item, file)
                    }}
                  />
                </label>
                {edited?.uploadRef && <span>文件已暂存</span>}
                <button type='button' onClick={() => changes.patch({ ...item, remove: true })}>
                  移除
                </button>
              </>
            )}
            {edited && (
              <button type='button' onClick={() => changes.undo(item)}>
                撤销本项修改
              </button>
            )}
          </fieldset>
        )
      })}
    </details>
  )
}
