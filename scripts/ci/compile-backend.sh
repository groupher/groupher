#!/usr/bin/env bash
# 同轮生产者和独立运行共用；消费者仍执行 Mix 自身的增量校验。
set -euo pipefail
backend_ci_root="${GITHUB_WORKSPACE:-$(git rev-parse --show-toplevel)}"
export BACKEND_PHASES="${BACKEND_PHASES:-$backend_ci_root/backend-phases.jsonl}"
cd "$backend_ci_root/backend/api"
export MIX_ENV="${APP_ENV:?missing APP_ENV}"
case "$MIX_ENV" in dev|test) ;; *) echo 'Unsupported compile environment' >&2; exit 1;; esac
node ../../scripts/ci/backend-phase.mjs application-cache-restore node ../../scripts/ci/elixir-app-cache.mjs restore
compile_log=$(mktemp)
trap 'rm -f "$compile_log"' EXIT
compile_args=(compile)
if [ "$MIX_ENV" = dev ]; then compile_args+=(--warnings-as-errors); fi
node ../../scripts/ci/backend-phase.mjs application-compile mix "${compile_args[@]}" | tee "$compile_log"
node ../../scripts/ci/elixir-app-cache.mjs record
node --input-type=module - "$compile_log" <<'JS'
import { readFileSync, appendFileSync } from 'node:fs'
const output = readFileSync(process.argv[2], 'utf8')
let files = 0, dependencyFiles = 0, application = 'groupher_server'
for (const line of output.split('\n')) {
  const header = line.match(/^==> (\S+)/)
  if (header) application = header[1]
  const count = line.match(/Compiling (\d+) files? \(\.ex\)/)
  if (count) {
    if (application === 'groupher_server') files += Number(count[1])
    else dependencyFiles += Number(count[1])
  }
}
appendFileSync(process.env.BACKEND_PHASES || `${process.env.GITHUB_WORKSPACE || '../..'}/backend-phases.jsonl`, JSON.stringify({phase: 'application-compile-count', environment: process.env.MIX_ENV, files, dependencyFiles}) + '\n')
console.log(`Application compiled files (${process.env.MIX_ENV}): ${files}`)
JS
