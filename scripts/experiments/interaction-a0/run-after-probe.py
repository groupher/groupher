#!/usr/bin/env python3
"""归因探针结束后串行执行成本与 Analysis 实验，避免本任务自身并行压测。"""
import argparse
import datetime
import hashlib
import json
import os
from pathlib import Path
import subprocess
import time
import re

root = Path('/Users/xieyiming/.codex/worktrees/interaction-async-a0/groupher')
parser = argparse.ArgumentParser()
parser.add_argument('--only-analysis', action='store_true')
parser.add_argument('--analysis-label', default='analysis-load-r2')
args = parser.parse_args()
if not args.analysis_label.replace('-', '').isalnum():
    raise SystemExit('实验标签只能使用字母、数字、横线')
folder = root / '.playwright/interaction-a0'
state_path = folder / 'after-probe-state.json'
state = {'status': 'waiting_for_probe', 'completed': []}


def save():
    temporary = state_path.with_suffix('.tmp')
    temporary.write_text(json.dumps(state, indent=2) + '\n')
    temporary.replace(state_path)


save()
while True:
    probe = json.loads((folder / 'bottleneck-probe-p2/state.json').read_text())
    if probe['status'] in ['complete', 'complete_with_failed_windows']:
        break
    if probe['status'] == 'source_changed':
        state.update(status='stopped_by_changed_probe_source')
        save()
        raise SystemExit(2)
    time.sleep(5)

sources = [
    'scripts/experiments/interaction-a0/stats.exs',
    'scripts/experiments/interaction-a0/stats-cost.exs',
    'scripts/experiments/interaction-a0/analysis.exs',
    'scripts/experiments/interaction-a0/boundary.exs',
    'scripts/experiments/interaction-a0/boundary-background.exs',
    'scripts/experiments/interaction-a0/boundary-failures.exs',
    'scripts/experiments/interaction-a0/runtime.exs',
    'backend/api/test/performance/interaction_a0/stats_cost_test.exs',
    'backend/api/test/performance/interaction_a0/analysis_test.exs',
    'backend/api/test/performance/interaction_a0/analysis_archive_test.exs',
    'backend/api/test/performance/interaction_a0/analysis_load_test.exs',
]
env = os.environ.copy()
env.update({'MIX_ENV': 'test', 'TEST_REF_ISOLATED': '1', 'A0_STATS_COST': '1',
            'A0_ANALYSIS_LOAD': '1',
            'A0_STATS_COST_REPORT': str(folder / 'stats-cost-r4.json'),
            'A0_ANALYSIS_REPORT': str(folder / 'analysis-load-precheck.json'),
            'A0_ANALYSIS_BACKOFF_REPORT': str(folder / 'analysis-backoff-load-precheck.json'),
            'A0_ANALYSIS_AUTO_REPORT': str(folder / 'analysis-auto-load-precheck.json'),
            'A0_ANALYSIS_ARCHIVE_REPORT': str(folder / 'analysis-archive-load-precheck.json'),
            'A0_ANALYSIS_LOAD_REPORT': str(folder / (args.analysis_label + '.json'))})
steps = [
    ('format', ['mix', 'format', *['../../' + f for f in sources if f.endswith('.exs')]]),
    ('stats-cost-r4', ['mix', 'test', 'test/performance/interaction_a0/stats_cost_test.exs', '--include', 'performance']),
    ('analysis-load-precheck', ['mix', 'test', 'test/performance/interaction_a0/analysis_test.exs', 'test/performance/interaction_a0/analysis_archive_test.exs', '--include', 'performance']),
    (args.analysis_label, ['mix', 'test', 'test/performance/interaction_a0/analysis_load_test.exs', '--include', 'performance']),
]
if args.only_analysis:
    steps = [step for step in steps if step[0] != 'stats-cost-r4']
if (folder / (args.analysis_label + '.json.ndjson')).exists():
    raise SystemExit('已有实验输出，拒绝覆盖')
for name, command in steps:
    if name == 'format':
        command = ['mix', 'format', *[os.path.relpath(root / f, root / 'backend/api') for f in sources]]
    state.update(status='running', active=name,
                 started_at=datetime.datetime.now(datetime.timezone.utc).isoformat())
    save()
    with (folder / (name + '.log')).open('w') as log:
        result = subprocess.run(command, cwd=root / 'backend/api', env=env, stdout=log, stderr=subprocess.STDOUT)
    if result.returncode:
        state.update(status='failed', exit_code=result.returncode)
        save()
        raise SystemExit(result.returncode)
    if name != 'format':
        log_text = (folder / (name + '.log')).read_text()
        expected = 7 if name == 'analysis-load-precheck' else 1
        passed = re.search(r'Result: (\d+) passed', log_text)
        valid = passed is not None and int(passed.group(1)) == expected
        if name == args.analysis_label:
            report = folder / (args.analysis_label + '.json')
            valid = valid and report.exists()
            if valid:
                rows = json.loads(report.read_text())['rows']
                valid = len(rows) == 2 and all(row['query_count'] > 0 and row['final_total'] == row['historical_net'] + row['today_input']['events'] + 51 for row in rows)
        if not valid:
            state.update(status='invalid_result', active=name,
                         reason='exit 0 is insufficient: expected executed tests and complete measurement artifacts')
            save()
            raise SystemExit(2)
    if name == 'format':
        snapshots = folder / 'source-snapshots'
        snapshots.mkdir(exist_ok=True)
        state['sources'] = {}
        for f in sources:
            content = (root / f).read_bytes()
            digest = hashlib.sha256(content).hexdigest()
            (snapshots / (digest + '-' + Path(f).name)).write_bytes(content)
            state['sources'][f] = digest
    else:
        if any(hashlib.sha256((root / f).read_bytes()).hexdigest() != digest for f, digest in state['sources'].items()):
            state.update(status='source_changed', active=name)
            save()
            raise SystemExit(2)
    state['completed'].append(name)
    save()
(folder / 'baseline-matrix/pause.flag').unlink(missing_ok=True)
historical = json.loads((folder / 'baseline-matrix/state.json').read_text())
state.update(status='complete', active=None, baseline_resumed=historical['status'] != 'superseded_at_boundary')
save()
