import type { TImportDecision, TImportTarget } from './spec'

/** One source belongs to at most one target. Skipping removes the source from the plan. */
export function mapSource(
  targets: TImportTarget[],
  sourceKey: string,
  destination?: TImportTarget,
): TImportTarget[] {
  const current = targets.find((item) => item.sourceCollectionKeys.includes(sourceKey))
  if (current?.targetKey === destination?.targetKey) return targets
  const remaining = targets
    .map((item) =>
      item === current
        ? {
            ...item,
            sourceCollectionKeys: item.sourceCollectionKeys.filter((key) => key !== sourceKey),
          }
        : item,
    )
    .filter((item) => item.sourceCollectionKeys.length)
  if (!destination) return remaining
  const existing = remaining.find((item) => item.targetKey === destination.targetKey)
  const merged = {
    ...destination,
    sourceCollectionKeys: [...(existing?.sourceCollectionKeys ?? []), sourceKey],
  }
  return [...remaining.filter((item) => item !== existing), merged]
}

/** Never carry an earlier decision into a changed source-to-target mapping. */
export function retainedDecisions(
  previous: TImportTarget[],
  next: TImportTarget[],
  decisions: TImportDecision[],
) {
  return decisions.filter((decision) => {
    const before = previous.find((item) => item.targetKey === decision.targetKey)
    const after = next.find((item) => item.targetKey === decision.targetKey)
    return before && after && JSON.stringify(before) === JSON.stringify(after)
  })
}
