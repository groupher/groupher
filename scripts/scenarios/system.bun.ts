import { test } from 'bun:test'
import { renameSync, writeFileSync } from 'node:fs'
import { resolve } from 'node:path'

import { ScenarioSeedError } from '../../scenarios/support/seed/local.ts'

const unit = JSON.parse(process.env.SCENARIO_UNIT!)
const { key, source, steps } = unit
const { run } = await import(resolve(source))

test(key, async () => {
  const results: { step: string; status: string }[] = []
  let invalid = false
  let failure: { type: string; step?: string; stage?: string; diagnostic?: string } | undefined
  let stage = 'environment'
  const file = process.env.SCENARIO_SAMPLE!
  const save = (status = 'failed') => {
    writeFileSync(
      file + '.tmp',
      JSON.stringify({
        key,
        status,
        steps: results,
        ...(failure ? { failure } : {}),
        ...(invalid ? { reason: '未知或重复步骤' } : {}),
      }),
    )
    renameSync(file + '.tmp', file)
  }
  const step = async (name: string, assertion: () => unknown) => {
    if (!steps.includes(name) || results.some((result) => result.step === name)) {
      invalid = true
      failure = { type: 'invalid_step', ...(steps.includes(name) ? { step: name } : {}) }
      save()
      throw new Error('未知或重复步骤')
    }
    const result = { step: name, status: 'failed' }
    failure ??= { type: 'interrupted', step: name }
    save()
    results.push(result)
    try {
      await assertion()
      result.status = 'passed'
      if (failure?.type === 'interrupted' && failure.step === name) failure = undefined
    } catch (error) {
      failure = {
        type: error instanceof Error && error.name === 'AssertionError' ? 'assertion' : 'error',
        step: name,
        ...(error instanceof ScenarioSeedError ? { stage, diagnostic: error.diagnostic } : {}),
      }
      throw error
    } finally {
      save()
    }
  }

  let status = 'failed'
  try {
    if (process.env.SCENARIO_SEED_RUN && (await Bun.stdin.text()) !== 'start')
      throw new Error('System 监督方未确认启动')
    if (unit.environment === 'local' || unit.environment === 'github') {
      const { runLocalCase } = await import('../../scenarios/support/environment/runner.ts')
      await runLocalCase(unit, step, run, undefined, (phase) => {
        stage = phase
      })
    } else {
      await run(step)
    }
    if (
      invalid ||
      results.length !== steps.length ||
      results.some((result) => result.status !== 'passed')
    ) {
      failure ??= { type: 'incomplete' }
      throw new Error('必需步骤未通过')
    }
    status = 'passed'
  } catch (error) {
    failure ??= {
      type: 'error',
      ...(unit.environment ? { stage } : {}),
      ...(error instanceof ScenarioSeedError ? { diagnostic: error.diagnostic } : {}),
    }
    throw error
  } finally {
    save(status)
  }
})
