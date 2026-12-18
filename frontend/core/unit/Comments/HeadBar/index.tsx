import { lazy, Suspense, useState } from 'react'

import type { TCommentsState } from '~/spec'

import type { TAPIMode, TEditState, TMode } from '../spec'
import { useCommentsHeadState } from '../useLogic'
import PublishBar from './PublishBar'
import useSalon from './salon'
import StateBar from './StateBar'

const PublishEditor = lazy(() => import('../Editor/PublishEditor'))

export type TProps = {
  mode: TMode
  apiMode: TAPIMode
  isAllFolded: boolean
  loading: boolean
  basicState: TCommentsState
  editState: TEditState
}

export default function HeadBar() {
  const s = useSalon()
  const { mode, apiMode, loading, isAllFolded, basicState, commentBody, submitState } =
    useCommentsHeadState()
  const [barMode, setBarMode] = useState('normal')

  return (
    <div className={s.wrapper}>
      {barMode === 'normal' && (
        <StateBar
          apiMode={apiMode}
          isAllFolded={isAllFolded}
          basicState={basicState}
          mode={mode}
          loading={loading}
          callEditor={() => setBarMode('publish')}
        />
      )}

      {barMode === 'publish' && (
        <>
          <PublishBar closeEditor={() => setBarMode('normal')} />
          <Suspense fallback={null}>
            <PublishEditor body={commentBody} submitState={submitState} />
          </Suspense>
        </>
      )}
    </div>
  )
}
