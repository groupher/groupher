import { appendFileSync, readFileSync } from 'node:fs'
// 这里只决定容量，不决定覆盖；新文件仍由每片的原生清单发现并完整核销。
let timings = []
try {
  const history = JSON.parse(readFileSync(process.env.VITEST_HISTORY, 'utf8'))
  timings = Object.values(history.timings).filter((ms) => Number.isFinite(ms) && ms > 0)
} catch {
  /* 缺少历史沿用保守四片。 */
}
const count = timings.length
  ? Math.max(1, Math.min(8, Math.ceil(timings.reduce((a, b) => a + b, 0) / 45000)))
  : 4
appendFileSync(
  process.env.GITHUB_OUTPUT,
  `count=${count}\nmatrix=${JSON.stringify(Array.from({ length: count }, (_, i) => i + 1))}\n`,
)
