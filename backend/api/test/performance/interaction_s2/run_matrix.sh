#!/usr/bin/env bash
# 顺序运行 S2 历史对照窗口。每次测量都会重建当前 worktree 的专属 dev 库。
# 仅用于允许清空的隔离 secondary；数据库操作由 Dev Hub 校验归属及运行状态。
set -euo pipefail

root=$(git rev-parse --show-toplevel)
cd "$root"
[[ $(git rev-parse --path-format=absolute --git-dir) != $(git rev-parse --path-format=absolute --git-common-dir) ]]
[[ -z $(git diff HEAD -- backend/api/lib backend/api/config) ]]

runs="$root/.playwright/interaction-s2"
mkdir -p "$runs"
out=$(mktemp -d "$runs/run-$(date -u +%Y%m%dT%H%M%SZ)-XXXXXX")
logs="$out"
echo "S2 results: $out"
export INTERACTION_S2=1 INTERACTION_A8=1 INTERACTION_A8_TEST_POOL_SIZE=2
export INTERACTION_A8_BACKGROUND_POOL=2 INTERACTION_A8_PAIRS=1 INTERACTION_A8_DIAGNOSTIC=1
export INTERACTION_S2_ROLE_SERIES=1
unset MIX_ENV
unset INTERACTION_S1_REVISION INTERACTION_A8_RESUME INTERACTION_A8_RECOVER_ONLY INTERACTION_A8_DETAIL_SQL
unset INTERACTION_A8_SUSTAINED INTERACTION_A8_STAGE_TRACE INTERACTION_A8_DOWNTIME_SECONDS INTERACTION_A8_ANALYSIS_DOWNTIME_SECONDS

run_case() {
  local label=$1 revision=$2 lanes=$3 seconds=$4 mode=$5 rate=$6 mixed=$7
  local log="$logs/$label.log" output="$out/$label.json"
  [[ ! -e "$output" && ! -e "$output.gz" ]]
  # 本机资源保护，至少留 3GiB 供当前隔离库写入与 PostgreSQL WAL 使用。
  local available
  available=$(df -Pk "$root" | awk 'NR==2 {print $4}')
  [[ "$available" -ge 3145728 ]]
  pnpm devhub db drop --target dev >> "$log" 2>&1
  pnpm devhub db create --target dev >> "$log" 2>&1
  pnpm devhub db migrate --target dev >> "$log" 2>&1

  (
    cd backend/api
    export MIX_ENV=test
    export INTERACTION_S2_REVISION="$revision" INTERACTION_A8_CONCURRENCY="$lanes"
    export INTERACTION_A8_SECONDS="$seconds" INTERACTION_A8_REPORT="$output"
    if [[ -n "$mode" ]]; then export INTERACTION_A8_MODE="$mode"; else unset INTERACTION_A8_MODE; fi
    if [[ -n "$rate" ]]; then export INTERACTION_S2_INPUT_RATE="$rate"; else unset INTERACTION_S2_INPUT_RATE; fi
    if [[ "$mixed" == '1' ]]; then export INTERACTION_A8_MIXED=1; else unset INTERACTION_A8_MIXED; fi

    if mix test test/performance/interaction_a8/runtime_load_test.exs --include performance --seed 0 >> "$log" 2>&1; then
      echo passed > "$logs/$label.status"
      return
    fi

    # 失败窗口保存原数据，恢复完成之前停止重建库或后续发压。
    echo "$label: failure; observing restart recovery" >&2
    if [[ -f "$output" ]]; then
      INTERACTION_A8_RESUME=1 INTERACTION_A8_RECOVER_ONLY=1 \
        INTERACTION_A8_REPORT="$out/$label-recovery.json" \
        mix test test/performance/interaction_a8/runtime_load_test.exs --include performance --seed 0 >> "$log" 2>&1
      # 仅排空预算失败且数据恢复后允许继续其他独立窗口。
      python3 - "$output" <<'PYTHON'
import json, sys
report = json.load(open(sys.argv[1]))
assert report["windows"]
assert all(w["errors"] == 0 and w["reader_errors"] == 0 and w["mismatches"] == 0 for w in report["windows"])
assert any(not w["drain_complete"] for w in report["windows"])
PYTHON
      echo failed-recovered > "$logs/$label.status"
      return
    fi
    return 1
  )
}

case "${1:-}" in
  probe)
    revision=${2:-candidate}
    rate=${3:-50}
    seconds=${4:-300}
    pool=${5:-2}
    [[ "$revision" =~ ^(baseline|round1|candidate)$ ]]
    [[ "$rate" == open || "$rate" =~ ^[1-9][0-9]*$ ]]
    [[ "$seconds" =~ ^[1-9][0-9]*$ ]]
    [[ "$pool" =~ ^(2|4|6)$ ]]
    export INTERACTION_A8_BACKGROUND_POOL="$pool"
    if [[ "$rate" == open ]]; then rate=""; fi
    run_case "probe-$revision-${rate:-open}-${seconds}s-pool$pool" "$revision" 24 "$seconds" distributed "$rate" 0
    ;;
  fixed)
    run_case fixed-50-baseline baseline 24 300 distributed 50 0
    run_case fixed-50-candidate candidate 24 300 distributed 50 0
    ;;
  matrix)
    run_case matrix-1-baseline baseline 4,12 30 '' '' 0
    run_case matrix-1-candidate candidate 4,12 30 '' '' 0
    run_case matrix-2-candidate candidate 4,12 30 '' '' 0
    run_case matrix-2-baseline baseline 4,12 30 '' '' 0
    run_case matrix-3-baseline baseline 4,12 30 '' '' 0
    run_case matrix-3-candidate candidate 4,12 30 '' '' 0
    ;;
  fairness)
    revision=${2:-baseline}
    [[ "$revision" =~ ^(baseline|round1)$ ]]
    run_case "fairness-$revision" "$revision" 12 30 hotspot '' 1
    run_case fairness-candidate candidate 12 30 hotspot '' 1
    ;;
  *) echo 'usage: run_matrix.sh fixed|matrix|fairness [baseline|round1]|probe [baseline|round1|candidate] [rate|open] [seconds] [2|4|6]' >&2; exit 2 ;;
esac
