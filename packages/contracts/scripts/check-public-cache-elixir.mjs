import { spawnSync } from 'node:child_process'
import { existsSync } from 'node:fs'
import { fileURLToPath } from 'node:url'

const root = fileURLToPath(new URL('../../../', import.meta.url))
const api = `${root}backend/api`
const jason = `${api}/_build/test/lib/jason/ebin`

if (!existsSync(`${jason}/Elixir.Jason.beam`)) {
  console.error(
    'public-cache:elixir requires Jason; run cd backend/api && MIX_ENV=test mix deps.get && MIX_ENV=test mix deps.compile jason',
  )
  process.exitCode = 11
} else {
  // 直接加载标签源码，绕过 Mix test 别名、应用启动和数据库初始化。
  const result = spawnSync(
    'elixir',
    [
      '-pa',
      jason,
      '-r',
      `${api}/lib/groupher_server/public_cache/const.ex`,
      '-r',
      `${api}/lib/groupher_server/public_cache/delivery_config.ex`,
      '-r',
      `${api}/lib/groupher_server/public_cache/tags.ex`,
      '-e',
      'ExUnit.start()',
      '-r',
      `${api}/test/groupher_server/public_cache_tags_test.exs`,
    ],
    { cwd: root, stdio: 'inherit', env: process.env },
  )
  if (result.error) console.error(`public-cache:elixir: ${result.error.message}`)
  // 子进程的退出码不属于合同检查协议；只有直接确认缺少执行器才报告环境错误。
  process.exitCode = result.error?.code === 'ENOENT' ? 11 : result.status === 0 ? 0 : 1
}
