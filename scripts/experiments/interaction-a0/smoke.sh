#!/usr/bin/env bash
set -euo pipefail
experiment_root="$(git rev-parse --show-toplevel)"
expected_root='/Users/xieyiming/.codex/worktrees/interaction-async-a0/groupher'
if [[ "$experiment_root" != "$expected_root" ]]; then
  echo '必须在登记的 A0 worktree 执行' >&2
  exit 1
fi
cd "$experiment_root"
pnpm --filter @groupher/local-dev-hub exec tsx "$experiment_root/scripts/scenarios/graphql.mjs" "$experiment_root/.playwright/interaction-a0/graphql"
cd backend/api
# Mix linked checkout guard 会独立核验 test 库归属。禁止用默认库覆盖。
export MIX_ENV=test TEST_REF_ISOLATED=1
export SCENARIO_GRAPHQL_DIR="$experiment_root/.playwright/interaction-a0/graphql"
export INTERACTION_LOAD_REPORT="$experiment_root/.playwright/interaction-a0/smoke.ndjson"
export INTERACTION_LOAD_CONCURRENCY=4 INTERACTION_LOAD_REQUESTS=8 INTERACTION_LOAD_WINDOW_MS=3000
mix test test/performance/posts/vote_load_test.exs --include performance
