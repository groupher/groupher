#!/usr/bin/env python3
"""六组统一入口交错采样；历史基线结束后运行，失败保留现场，不自动重启。"""
import datetime
import hashlib
import json
from pathlib import Path
import subprocess
import time

main = Path('/Users/xieyiming/.codex/worktrees/interaction-async-a0/groupher')
sql = Path('/Users/xieyiming/.codex/worktrees/interaction-a0-g0-cost/groupher')
dev = Path('/Users/xieyiming/.codex/worktrees/interaction-a0-g0-dev-control/groupher')
evidence = main / 'docs/feature/interaction/roadmap/async-reaction-stats-a0/evidence'
prerequisite_path = evidence / 'comparison-prerequisites.json'
if not prerequisite_path.exists():
    raise SystemExit('缺少统一采样执行器与冻结预算的验证登记')
prerequisites = json.loads(prerequisite_path.read_text())
if prerequisites.get('status') != 'profile_ready' or prerequisites.get('runtime_profile') != 'p3-ordinary-pools-consumer-progress':
    raise SystemExit('采样运行配置尚未核验')
if not prerequisites.get('proofs'):
    raise SystemExit('前置批次没有证据索引')
for proof in prerequisites['proofs']:
    path = (evidence / proof['file']).resolve()
    if not path.is_relative_to(evidence) or hashlib.sha256(path.read_bytes()).hexdigest() != proof['sha256']:
        raise SystemExit('前置证据路径或哈希不匹配')
folder = main / '.playwright/interaction-a0/comparison-matrix-p3'
folder.mkdir(exist_ok=False)
state_path = folder / 'state.json'
baseline = main / '.playwright/interaction-a0/baseline-matrix'
sources = [
    'scripts/experiments/interaction-a0/runtime.exs',
    'scripts/experiments/interaction-a0/boundary.exs',
    'scripts/experiments/interaction-a0/boundary-background.exs',
    'scripts/experiments/interaction-a0/boundary-failures.exs',
    'scripts/experiments/interaction-a0/cost.exs',
    'scripts/experiments/interaction-a0/prior-state.exs',
    'backend/api/test/performance/interaction_a0/comparison_load_test.exs',
    'scripts/experiments/interaction-a0/run-comparison.py',
]


def hashes(root):
    return {f: hashlib.sha256((root / f).read_bytes()).hexdigest() for f in sources}


frozen = hashes(main)
if hashes(sql) != frozen or hashes(dev) != frozen:
    raise SystemExit('两 checkout 实验源码不同')
(folder / 'sources.json').write_text(json.dumps(frozen, indent=2) + '\n')
state = {'status': 'waiting_for_historical_baselines', 'completed': [], 'supply': 16000,
         'negative_results': [], 'fixture_profile': 'prior_state', 'normal_cost_instrumentation': False}


def save():
    tmp = state_path.with_suffix('.tmp')
    tmp.write_text(json.dumps(state, indent=2) + '\n')
    tmp.replace(state_path)


save()
while True:
    old = json.loads((baseline / 'state.json').read_text())
    if old['status'] in ['complete', 'superseded_at_boundary']:
        break
    if old['status'] == 'failed':
        state.update(status='blocked_by_failed_historical_window', historical=old)
        save()
        raise SystemExit('历史窗口失败，保留现场')
    time.sleep(.5)

for case in ['hotspot', 'distributed', 'hot_read']:
    for concurrency in [4, 12, 24]:
        for repeat in [1, 2, 3]:
            order = ['g0-dev', 'g0-sql', 'g1', 'g2', 'g3', 'g4']
            if repeat == 2:
                order.reverse()
            elif repeat == 3:
                order = order[3:] + order[:3]
            for group in order:
                label = f'p3-{group}-{case}-c{concurrency}-r{repeat}'
                while (baseline / 'pause.flag').exists():
                    state.update(status='waiting_at_boundary', next=label)
                    save()
                    time.sleep(.25)
                if hashes(main) != frozen or hashes(sql) != frozen or hashes(dev) != frozen:
                    state.update(status='source_changed', next=label)
                    save()
                    raise SystemExit('冻结源码变化，停止矩阵，不混用版本')
                root = {'g0-sql': sql, 'g0-dev': dev}.get(group, main)
                state.update(status='running', active=label,
                             started_at=datetime.datetime.now(datetime.timezone.utc).isoformat())
                save()
                result = subprocess.run([
                    'python3', str(main / 'scripts/experiments/interaction-a0/run-comparison.py'),
                    '--group', group, '--case', case, '--concurrency', str(concurrency),
                    '--requests', '16000', '--fixture', 'prior_state', '--label', label,
                ], cwd=root)
                run = root / '.playwright/interaction-a0' / label
                manifest_path = run / 'manifest.json'
                manifest = json.loads(manifest_path.read_text()) if manifest_path.exists() else {}
                negative = (manifest.get('measurement_status') == 'foreground_recorded'
                            and manifest.get('acceptance_status') == 'negative_background_result')
                if result.returncode == 0 or negative:
                    negative_args = ['--include-negative'] if negative else []
                    result = subprocess.run([
                        'python3', str(main / 'scripts/experiments/interaction-a0/summarize-baseline.py'),
                        str(run), '--output', str(run / 'summary.json'),
                    ] + negative_args, cwd=main)
                if result.returncode:
                    state.update(status='failed', exit_code=result.returncode)
                    save()
                    raise SystemExit(result.returncode)
                state['completed'].append(label)
                if negative:
                    state['negative_results'].append(label)
                save()
state.update(status='complete_with_negative_results' if state['negative_results'] else 'complete', active=None)
save()
