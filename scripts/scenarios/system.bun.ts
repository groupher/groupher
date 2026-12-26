import { test } from 'bun:test'
import { writeFileSync } from 'node:fs'
import { resolve } from 'node:path'

const { key, source, steps } = JSON.parse(process.env.SCENARIO_UNIT!)
const { run } = await import(resolve(source))

test(key, async () => {
  const results: { step: string; status: string }[] = []
  let invalid = false
  const step = async (name: string, assertion: () => unknown) => {
    if (!steps.includes(name) || results.some((result) => result.step === name)) {
      invalid = true
      throw new Error('未知或重复步骤')
    }
    const result = { step: name, status: 'failed' }
    results.push(result)
    await assertion()
    result.status = 'passed'
  }

  let status = 'failed'
  try {
    await run(step)
    if (
      invalid ||
      results.length !== steps.length ||
      results.some((result) => result.status !== 'passed')
    )
      throw new Error('必需步骤未通过')
    status = 'passed'
  } finally {
    writeFileSync(
      process.env.SCENARIO_SAMPLE!,
      JSON.stringify({
        key,
        status,
        steps: results,
        ...(invalid ? { reason: '未知或重复步骤' } : {}),
      }),
    )
  }
})
