'use client'

import * as Icon from '@groupher/icons/site'
import { useRef } from 'react'

import Button from '~/ui/Buttons/Button'

import { ASSETS_HUB_ACCEPT_MIME, ASSETS_HUB_LABEL } from '../constant'
import useSalon from './salon/upload_button'

type TProps = {
  busy: boolean
  onUpload: (file: File) => Promise<void>
}

export default function UploadButton({ busy, onUpload }: TProps) {
  const s = useSalon()
  const inputRef = useRef<HTMLInputElement>(null)

  return (
    <>
      <Button loading={busy} disabled={busy} size='small' onClick={() => inputRef.current?.click()}>
        <span className={s.buttonContent}>
          <Icon.Upload className='size-3.25 shrink-0' />
          {ASSETS_HUB_LABEL.UPLOAD}
        </span>
      </Button>

      <input
        ref={inputRef}
        className={s.fileInput}
        type='file'
        accept={ASSETS_HUB_ACCEPT_MIME}
        aria-label={ASSETS_HUB_LABEL.FILE_INPUT}
        onChange={(event) => {
          const file = event.target.files?.[0]
          if (file) void onUpload(file)
          event.target.value = ''
        }}
      />
    </>
  )
}
