/**
 * 用尝试坐标定位工作流实例，重复派发沿用同一标识。
 *
 * 派发参数 -> 实例 ID -> 查询或创建工作流
 */
type Instance = {
  id: string
  status(): Promise<{ status: string }>
}

type Binding<T> = {
  create(options: { id: string; params: T }): Promise<Instance>
  get(id: string): Promise<Instance>
}

export type Dispatch =
  | { jobId: string; phase: 'analyze'; attempt: number }
  | { jobId: string; phase: 'apply'; attempt: number; planRevision: number; unitId: string }

/** 检查小写十六进制 UUID 的分段格式。 */
export const uuid = (value: unknown): value is string =>
  typeof value === 'string' && /^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/.test(value)

/** 检查尝试次数和计划修订是否为正安全整数。 */
export const positive = (value: unknown): value is number =>
  typeof value === 'number' && Number.isSafeInteger(value) && value > 0

/** Only attempt coordinates cross the dispatch boundary. */
export const decodeDispatch = (input: unknown): Dispatch | null => {
  if (!input || typeof input !== 'object' || Array.isArray(input)) return null
  const { jobId, phase, attempt, planRevision, unitId } = input as Record<string, unknown>
  if (!uuid(jobId) || !positive(attempt)) return null
  const fields = Object.keys(input).length
  if (phase === 'analyze' && fields === 3) return { jobId, phase, attempt }
  if (phase === 'apply' && fields === 5 && positive(planRevision) && uuid(unitId)) {
    return { jobId, phase, attempt, planRevision, unitId }
  }
  return null
}

/** 分析实例使用任务、阶段和尝试次数，应用实例另含计划修订和单元 ID。 */
export const workflowInstanceId = (key: Dispatch): string => {
  const base = `import-${key.jobId}-${key.phase}-${key.attempt}`
  return key.phase === 'analyze' ? base : `${base}-${key.planRevision}-${key.unitId}`
}

export class FailedWorkflow extends Error {
  constructor(
    readonly instanceId: string,
    readonly status: 'errored' | 'terminated',
  ) {
    super('import_workflow_failed')
  }
}

/** 按实例 ID 查询工作流绑定返回的状态。 */
export const workflowStatus = async (binding: Binding<Dispatch>, id: string): Promise<string> => {
  const instance = await binding.get(id)
  const { status } = await instance.status()
  return status
}

const exists = async (binding: Binding<Dispatch>, id: string): Promise<boolean> => {
  const status = await workflowStatus(binding, id).catch(() => 'unknown')
  if (status === 'errored' || status === 'terminated') throw new FailedWorkflow(id, status)
  return status !== 'unknown'
}

/** A failed create can mean a concurrent delivery won or the response was lost. */
export const startWorkflow = async (binding: Binding<Dispatch>, key: Dispatch): Promise<string> => {
  const id = workflowInstanceId(key)
  if (await exists(binding, id)) return id
  try {
    await binding.create({ id, params: key })
  } catch (cause) {
    if (!(await exists(binding, id))) throw cause
  }
  return id
}
