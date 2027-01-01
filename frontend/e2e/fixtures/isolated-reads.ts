/** 独立浏览器上下文的只读请求全部结束后，再进入写操作或夹具清理。 */
export async function isolatedReads<A, B>(first: Promise<A>, second: Promise<B>) {
  const [left, right] = await Promise.allSettled([first, second])
  if (left.status === 'rejected' && right.status === 'rejected')
    throw new AggregateError([left.reason, right.reason], 'Both browser reads failed')
  if (left.status === 'rejected') throw left.reason
  if (right.status === 'rejected') throw right.reason
  return [left.value, right.value] as const
}
