export function reconcileInstances(
  adopted: string[],
  executions: { key: string; attempts: { retry: number }[] }[] | undefined,
  issues: { code: string; key?: string }[],
): {
  actual: string[] | null
  missing: string[] | null
  extra: string[] | null
  ambiguous: string[]
}

export function assertionValues(ref?: string): { expected: boolean; actual: boolean } | undefined
