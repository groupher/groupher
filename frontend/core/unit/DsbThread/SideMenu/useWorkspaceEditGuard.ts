import { useLayoutEffect, useRef } from 'react'

import { registerWorkspaceEdit } from './beforeBack'

/** Tracks live draft and save state for route navigation, account logout and unload. */
export default function useWorkspaceEditGuard(dirty: boolean, busy = false, discard?: () => void) {
  const state = useRef({ dirty, busy, discard })
  useLayoutEffect(() => {
    state.current = { dirty, busy, discard }
  }, [dirty, busy, discard])
  useLayoutEffect(
    () =>
      registerWorkspaceEdit({
        dirty: () => state.current.dirty,
        busy: () => state.current.busy,
        discard: () => state.current.discard?.(),
      }),
    [],
  )
}
