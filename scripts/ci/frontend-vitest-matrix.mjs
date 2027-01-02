import { appendFileSync, readFileSync } from 'node:fs'
// 容量只读受信目标与历史，覆盖仍由原生文件清单和收据核销。
const plan = process.env.CI_RUNTIME_PLAN ? JSON.parse(process.env.CI_RUNTIME_PLAN) : null
const targets = plan?.targets?.vitest ?? ['full-suite']
let timings = {}
try {
  timings = JSON.parse(readFileSync(process.env.VITEST_HISTORY, 'utf8')).timings
} catch {}
const files = targets.includes('full-suite') ? Object.keys(timings) : targets
const costs = files.map((file) => timings[file]).filter((ms) => Number.isFinite(ms) && ms > 0)
// 双worker历史总成本除以两条执行lane；准备成本计入，避免7片重复准备。
const work = costs.reduce((sum, ms) => sum + ms, 0) / 2
const count = Math.max(1, Math.min(2, files.length || 1, Math.ceil(work / 120000) || 1))
appendFileSync(
  process.env.GITHUB_OUTPUT,
  `count=${count}\nmatrix=${JSON.stringify(Array.from({ length: count }, (_, i) => i + 1))}\n`,
)
