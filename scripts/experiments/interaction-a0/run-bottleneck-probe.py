#!/usr/bin/env python3
"""六组真实热点归因探针；不声称完成 A0.4 前置批次或正式三轮验收。"""
import datetime
import argparse
import hashlib
import json
from pathlib import Path
import subprocess

main = Path('/Users/xieyiming/.codex/worktrees/interaction-async-a0/groupher')
roots = {
    'g0-dev': main.parents[1] / 'interaction-a0-g0-dev-control/groupher',
    'g0-sql': main.parents[1] / 'interaction-a0-g0-cost/groupher',
}
folder = main / '.playwright/interaction-a0/bottleneck-probe-p2'
parser = argparse.ArgumentParser()
parser.add_argument('--resume-after-failed-window', action='store_true')
args = parser.parse_args()
folder.mkdir(exist_ok=args.resume_after_failed_window)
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
state = {'status': 'starting', 'completed': [], 'failed': [], 'sources': frozen,
         'scope': 'single-round hotspot diagnostic; not formal repeated architecture acceptance',
         'concurrency': 24, 'window_ms': 30000, 'fixture_supply': 36000}
if args.resume_after_failed_window:
    previous = json.loads((folder / 'state.json').read_text())
    if previous['status'] != 'failed' or previous['sources'] != frozen:
        raise SystemExit('仅允许恢复已终止且源码相同的失败探针')
    state = previous
    state.setdefault('failed', []).append({'label': state['active'], 'exit_code': state['exit_code']})


def save():
    temp = folder / 'state.tmp'
    temp.write_text(json.dumps(state, indent=2) + '\n')
    temp.replace(folder / 'state.json')


save()
for group in ['g0-dev', 'g0-sql', 'g1', 'g2', 'g3', 'g4']:
    label = f'diagnostic-p2-{group}-hotspot-c24-r1'
    if any(x['group'] == group for x in state['completed']) or any(x['label'] == label for x in state['failed']):
        continue
    for root in [main, *roots.values()]:
        if hashes(root) != frozen:
            state.update(status='source_changed', next=group)
            save()
            raise SystemExit('实验源码发生变化，停止归因探针')
    root = roots.get(group, main)
    state.update(status='running', active=label,
                 started_at=datetime.datetime.now(datetime.timezone.utc).isoformat())
    save()
    result = subprocess.run([
        'python3', str(main / 'scripts/experiments/interaction-a0/run-comparison.py'),
        '--group', group, '--case', 'hotspot', '--concurrency', '24',
        '--requests', '36000', '--fixture', 'prior_state', '--label', label,
    ], cwd=root)
    run = root / '.playwright/interaction-a0' / label
    if result.returncode == 0:
        result = subprocess.run([
            'python3', str(main / 'scripts/experiments/interaction-a0/summarize-baseline.py'),
            str(run), '--output', str(run / 'summary.json'),
        ], cwd=main)
    if result.returncode:
        state['failed'].append({'label': label, 'exit_code': result.returncode})
        state.update(status='window_failed_continuing_diagnostic', exit_code=result.returncode)
        save()
        continue
    state['completed'].append({'group': group, 'summary': str(run / 'summary.json')})
    save()
state.update(status='complete_with_failed_windows' if state['failed'] else 'complete', active=None)
save()
