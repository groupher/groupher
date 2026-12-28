import type { TWidgetItemEdit } from '@groupher/contracts/content-publish'
import { useCallback, useEffect, useMemo, useState } from 'react'

import { createCommandHandle } from '~/query/mutation/optimistic/execute'

/** Holds accepted upload references and the receipt identity for one open editor. */
export default function useChanges(scope: string) {
  const fresh = useCallback(
    () => ({
      commandId: createCommandHandle({ operation: 'widget.items.edit' }).commandId,
      edits: [] as TWidgetItemEdit[],
      busy: false,
    }),
    [],
  )
  const [state, setState] = useState(fresh)
  const reset = useCallback(() => setState(fresh()), [fresh])
  useEffect(reset, [scope, reset])
  return useMemo(
    () => ({
      ...state,
      reset,
      setBusy: (busy: boolean) => setState((old) => ({ ...old, busy })),
      patch: (item: TWidgetItemEdit) =>
        setState((old) => {
          const edits = old.edits.filter(
            (prev) => prev.itemType !== item.itemType || prev.id !== item.id,
          )
          const current = old.edits.find(
            (prev) => prev.itemType === item.itemType && prev.id === item.id,
          )
          const next = item.remove ? item : { ...current, ...item }
          return { ...old, edits: [...edits, next] }
        }),
      undo: (item: Pick<TWidgetItemEdit, 'id' | 'itemType'>) =>
        setState((old) => ({
          ...old,
          edits: old.edits.filter((prev) => prev.itemType !== item.itemType || prev.id !== item.id),
        })),
    }),
    [state, reset],
  )
}

export type TWidgetItemChanges = ReturnType<typeof useChanges>
