import { mkdirSync, realpathSync, writeFileSync } from 'node:fs'
import { dirname, relative } from 'node:path'

import type {
  FullConfig,
  Reporter,
  Suite,
  TestCase,
  TestResult,
  TestStep,
} from '@playwright/test/reporter'

function businessSteps(steps: TestStep[], required: string[]) {
  return steps.flatMap((step): { id: string; status: string; durationMs: number }[] => {
    const children = businessSteps(step.steps, required)
    if (step.category !== 'test.step' || !required.includes(step.title)) return children
    return [
      {
        id: step.title,
        status: step.error ? 'failed' : 'passed',
        durationMs: step.duration,
      },
      ...children,
    ]
  })
}

export default class ScenarioReporter implements Reporter {
  private attempts: unknown[] = []
  private workers = 1
  private rootDir = ''

  onBegin(config: FullConfig, suite: Suite) {
    this.workers = config.workers
    this.rootDir = realpathSync(config.rootDir)
    const inventory = process.env.SCENARIO_E2E_INVENTORY
    if (inventory) {
      const tests = suite.allTests().map((test) => ({
        key: test.annotations.find(({ type }) => type === 'e2e-key')?.description,
        file: relative(this.rootDir, test.location.file),
      }))
      writeFileSync(inventory, JSON.stringify(tests))
    }
  }

  onTestEnd(test: TestCase, result: TestResult) {
    const key = test.annotations.find(({ type }) => type === 'e2e-key')?.description
    const requiredSteps = test.annotations.flatMap(({ type, description }) =>
      type === 'scenario-step' && description ? [description] : [],
    )
    const steps = businessSteps(result.steps, requiredSteps)
    const evidence = Object.fromEntries(
      result.attachments
        .filter(
          ({ name, body }) =>
            body &&
            /^(post\.(upvote|undo-upvote)|ssr\.post\.detail|comment\.page|inbox\.delivery|inbox\.private-arrival|inbox\.private-merge)$/.test(
              name,
            ),
        )
        .map(({ name, body }) => [name, JSON.parse(body!.toString())]),
    )
    this.attempts.push({
      key,
      file: relative(this.rootDir, test.location.file),
      seedRun: test.annotations.find(({ type }) => type === 'seed run')?.description,
      attempt: result.retry,
      workerIndex: result.workerIndex,
      parallelIndex: result.parallelIndex,
      startedAt: result.startTime.toISOString(),
      finishedAt: new Date(result.startTime.getTime() + result.duration).toISOString(),
      observations: result.attachments
        .filter(
          ({ name, body }) => body && ['scenario.observation', 'scenario.poll'].includes(name),
        )
        .map(({ name, body }) => ({ type: name, ...JSON.parse(body!.toString()) })),
      status: result.status,
      durationMs: result.duration,
      steps,
      requiredSteps,
      evidence,
    })
  }

  onEnd() {
    const path = process.env.SCENARIO_E2E_REPORT
    if (!path || process.env.SCENARIO_E2E_INVENTORY) return
    mkdirSync(dirname(path), { recursive: true })
    writeFileSync(
      path,
      JSON.stringify(
        {
          plan: process.env.SCENARIO_PLAN_ID,
          workers: this.workers,
          attempts: this.attempts,
        },
        null,
        2,
      ),
    )
  }
}
