import { appendFileSync } from 'node:fs'
const workspaces = {
  core: '@groupher/frontend-core',
  workspace: '@groupher/frontend-workspace',
  community: '@groupher/frontend-community',
  apply: '@groupher/frontend-apply',
  landing: '@groupher/frontend-landing',
  'inspire-me': '@groupher/inspire-me',
}
const plan = process.env.CI_PLAN ? JSON.parse(process.env.CI_PLAN) : null
const selected = (name, defaults) => {
  const values = plan ? plan.targets?.[name] : defaults
  if (!Array.isArray(values) || values.some((value) => !defaults.includes(value)))
    throw Error(`无效的受信目标清单: ${name}`)
  return [...new Set(values)]
}
const output = (name, value) =>
  appendFileSync(
    process.env.GITHUB_OUTPUT,
    `${name}=${typeof value === 'string' ? value : JSON.stringify(value)}\n`,
  )
if (process.argv[2] === 'quality') {
  for (const [name, key] of [
    ['frontend', 'targets'],
    ['reactDoctor', 'react_doctor_targets'],
  ]) {
    const values = selected(name, Object.keys(workspaces))
    output(key, { include: values.map((target) => ({ target, workspace: workspaces[target] })) })
    output(`has_${key}`, String(values.length > 0))
  }
} else if (process.argv[2] === 'e2e') {
  const targets = selected('e2e', ['workspace', 'landing', 'auth'])
  for (const target of ['workspace', 'landing', 'auth'])
    output(target, String(targets.includes(target)))
  output('shared', 'false')
} else throw Error('缺少目标类型')
