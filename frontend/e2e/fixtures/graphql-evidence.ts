export type SqlSample = { requestId: string; status: string; sqlCount: number }

/** Sums only complete, successful windows with a unique backend sample per browser request. */
export function summarizePageSql(operations: { succeeded: boolean; sql?: SqlSample }[]) {
  const ids = new Set<string>()
  let count = 0
  for (const { succeeded, sql } of operations) {
    if (
      !succeeded ||
      sql?.status !== 'collected' ||
      !sql.requestId ||
      ids.has(sql.requestId) ||
      !Number.isSafeInteger(sql.sqlCount) ||
      sql.sqlCount < 0
    ) {
      return { status: 'not-collected' } as const
    }
    ids.add(sql.requestId)
    count += sql.sqlCount
  }
  return ids.size
    ? ({ status: 'collected', count } as const)
    : ({ status: 'not-collected' } as const)
}
