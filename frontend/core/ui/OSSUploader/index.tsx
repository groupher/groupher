/*
 * OSSUploader
 */

import TurboSVG from '@groupher/icons/artwork/Turbo'
import CrossSVG from '@groupher/icons/site/Close'
import UploadSVG from '@groupher/icons/site/Upload'
import { type FC, type ReactNode, useCallback, useRef, useState } from 'react'

import { assetPath } from '~/helper'
import { Script } from '~/platform'
import uid from '~/utils/uid'

import { handleUploadFile, initOSSClient } from './helper'
import PreviewBlock from './PreviewBlock'
import useSalon, { cn } from './salon'

type TProps = {
  children: ReactNode
  onUploadDone?: (url: string) => void
  onDelete?: () => void
  filePrefix?: string | null
  fileType?: string
  previewUrl?: string
}

const OSSUploader: FC<TProps> = ({
  children,
  fileType = 'image/*',
  filePrefix = null,
  onUploadDone = console.log,
  onDelete = console.log,
  previewUrl = '', // 'https://static.groupher.com/ugc/_tmp/2023-10-13/Linth.png',
}) => {
  const s = useSalon()

  const [uniqueId, setUniqueId] = useState<string | null>(null)
  const [loading, setLoading] = useState(false)
  const ossClientRef = useRef<ReturnType<typeof initOSSClient> | null>(null)

  const labelRef = useRef<HTMLLabelElement | null>(null)

  const handleScriptLoad = useCallback(() => {
    const ossClient = initOSSClient()

    ossClientRef.current = ossClient
    setUniqueId(uid.gen())
  }, [])

  const onStart = () => setLoading(true)

  const onDone = (url) => {
    setLoading(false)
    // console.log('## ## url: ', url)
    // console.log('## ## asset url: ', assetPath(url))
    onUploadDone(assetPath(url))
  }

  const onError = useCallback((_msg) => {
    setLoading(false)
  }, [])

  const callbacks = { onStart, onDone, onError }
  const showPreview = !!previewUrl

  return (
    <div className={s.wrapper}>
      <Script
        src='https://gosspublic.alicdn.com/aliyun-oss-sdk-6.18.1.min.js'
        onLoad={handleScriptLoad}
      />

      {showPreview && (
        <button type='button' className={s.crossIcon} onClick={onDelete}>
          <CrossSVG className={s.crossIcon} />
        </button>
      )}

      <div className={s.inner}>
        <input
          className={s.inputFile}
          id={`file-${uniqueId}`}
          type='file'
          name={`file-${uniqueId}`}
          accept={fileType}
          onChange={(e) => handleUploadFile(ossClientRef.current, e, filePrefix, callbacks)}
        />
        <label
          ref={labelRef}
          className={cn(s.label, loading && 'brightness-75')}
          htmlFor={`file-${uniqueId}`}
        >
          {showPreview ? <PreviewBlock url={previewUrl} /> : children}
        </label>

        {!loading && (
          <UploadSVG onClick={() => labelRef.current?.click()} className={s.uploadIcon} />
        )}
        {loading && <TurboSVG className={s.turboIcon} />}
      </div>
    </div>
  )
}

export default OSSUploader
