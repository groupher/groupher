/** 按首轮执行核对实例基数。保留重复执行和缺项，重试与到达顺序不提供实例身份。 */
export function reconcileInstances(adopted, executions, issues) {
  const ambiguous = new Set(
    issues
      .filter((issue) => issue.code === 'ambiguous-key' || issue.code === 'invalid-retry')
      .flatMap((issue) => (issue.key ? [issue.key] : [])),
  )
  const remaining = new Map()
  for (const key of adopted) {
    const count = remaining.get(key) ?? 0
    if (count) ambiguous.add(key)
    remaining.set(key, count + 1)
  }
  if (!executions || issues.some((issue) => issue.code === 'missing-report')) {
    return { actual: null, missing: null, extra: null, ambiguous: [...ambiguous] }
  }
  const actual = []
  const seen = new Set()
  const extra = []
  for (const { key, attempts } of executions) {
    for (const attempt of attempts) {
      if (attempt.retry !== 0) continue
      if (seen.has(key)) ambiguous.add(key)
      seen.add(key)
      actual.push(key)
      const count = remaining.get(key) ?? 0
      if (count) remaining.set(key, count - 1)
      else extra.push(key)
    }
  }
  const missing = adopted.filter((key) => {
    const count = remaining.get(key) ?? 0
    if (count) remaining.set(key, count - 1)
    return count > 0
  })
  return { actual, missing, extra, ambiguous: [...ambiguous] }
}

/** 仅显示采集器明确识别的布尔等式，禁止展示原生异常文本。 */
export function assertionValues(ref) {
  const match = ref?.match(/^failure-[a-f0-9]{64}-(true-false|false-true)$/)
  if (match) return { expected: match[1] === 'true-false', actual: match[1] === 'false-true' }
}
