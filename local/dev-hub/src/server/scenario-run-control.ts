import { randomUUID } from 'node:crypto'

export type ScenarioPreview = {
  plan: string
  candidate: string
  keys: readonly string[]
}

type Phase = 'running' | 'cancelling' | 'completed' | 'cancelled' | 'failed'
type Cleanup = 'cleaned' | 'pending' | 'unconfirmed'
type Receipt = {
  id: string
  plan: string
  phase: Phase
  cleanup: Cleanup
  completed: number
  total: number
}

export class ScenarioControlError extends Error {}
export class ScenarioRunMissing extends ScenarioControlError {}

type Options = {
  preview: (ids: readonly string[]) => Promise<ScenarioPreview>
  execute: (
    preview: ScenarioPreview,
    signal: AbortSignal,
    progress: (completed: number) => void,
  ) => Promise<{
    passed: boolean
    cleanup: Cleanup
  }>
}

/** 为同一 Hub 保留一份短时预览和一个活跃运行。环境级持久准入由 Runner 负责。 */
export class ScenarioRunControl {
  private grant?: {
    id: string
    instance: string
    ids: readonly string[]
    plan: string
    total: number
    expires: number
  }
  private active?: {
    receipt: Receipt
    instance: string
    controller: AbortController
    settled: Promise<void>
  }
  private closed = false

  constructor(private readonly options: Options) {}

  async preview(instance: string, ids: readonly string[]) {
    if (
      this.closed ||
      !instance ||
      !Array.isArray(ids) ||
      !ids.length ||
      ids.length > 20 ||
      ids.some((id) => typeof id !== 'string' || !/^[a-z][a-z0-9.-]{0,100}$/.test(id)) ||
      new Set(ids).size !== ids.length
    )
      throw new ScenarioControlError('场景范围无效')
    const selected = [...ids]
    const preview = await this.options.preview(selected)
    if (this.closed) throw new ScenarioControlError('Hub 正在关闭')
    const id = randomUUID()
    this.grant = {
      id,
      instance,
      ids: selected,
      plan: preview.plan,
      total: preview.keys.length,
      expires: Date.now() + 60_000,
    }
    return { id, ...preview }
  }

  start(instance: string, id: string) {
    const grant = this.grant
    if (
      this.closed ||
      !instance ||
      !grant ||
      grant.id !== id ||
      grant.instance !== instance ||
      grant.expires <= Date.now()
    )
      throw new ScenarioControlError('预览已失效')
    if (this.active && ['running', 'cancelling'].includes(this.active.receipt.phase))
      throw new ScenarioControlError('已有场景运行')
    this.grant = undefined
    const controller = new AbortController()
    const receipt: Receipt = {
      id,
      plan: grant.plan,
      phase: 'running',
      cleanup: 'unconfirmed',
      completed: 0,
      total: grant.total,
    }
    const settled = this.execute(grant, receipt, controller.signal)
    this.active = { receipt, instance, controller, settled }
    return { ...receipt }
  }

  private async execute(
    grant: { ids: readonly string[]; plan: string },
    receipt: Receipt,
    signal: AbortSignal,
  ) {
    try {
      const preview = await this.options.preview(grant.ids)
      if (preview.plan !== grant.plan) throw new ScenarioControlError('候选或计划已变化')
      const result = signal.aborted
        ? { cleanup: 'cleaned' as const, passed: false }
        : await this.options.execute(preview, signal, (completed) => {
            receipt.completed = completed
          })
      receipt.cleanup = result.cleanup
      receipt.phase = signal.aborted
        ? 'cancelled'
        : result.passed && result.cleanup === 'cleaned'
          ? 'completed'
          : 'failed'
    } catch {
      receipt.phase = signal.aborted ? 'cancelled' : 'failed'
    }
  }

  status(instance: string, id: string) {
    const current = this.active
    if (current?.instance !== instance || current.receipt.id !== id)
      throw new ScenarioRunMissing('运行身份不匹配')
    return { ...current.receipt }
  }

  cancel(instance: string, id: string) {
    const receipt = this.status(instance, id)
    if (receipt.phase === 'running' && this.active) {
      this.active.receipt.phase = 'cancelling'
      this.active.controller.abort()
    }
    return this.status(instance, id)
  }

  async close() {
    this.closed = true
    this.grant = undefined
    if (!this.active) return
    this.cancel(this.active.instance, this.active.receipt.id)
    await this.active.settled
  }
}
