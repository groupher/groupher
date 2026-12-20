#!/usr/bin/env python3
"""D1/D2登记的63窗串行对照；只在窗口边界预约详细诊断。"""
import datetime
import fcntl
import os
import hashlib
import json
import subprocess
import time
from pathlib import Path

MAIN = Path('/Users/xieyiming/.codex/worktrees/interaction-async-a0/groupher')
SQL = Path('/Users/xieyiming/.codex/worktrees/interaction-a0-g0-cost/groupher')
COHORT = MAIN / '.playwright/interaction-a0/diagnostics/cohort-v2'
EVIDENCE = MAIN / 'docs/feature/interaction/roadmap/async-reaction-stats-a0/diagnostics/evidence'
FREEZE = EVIDENCE / 'runtime-freeze-v2.json'
ARMS = {
    'a-sql': (SQL, 'g0-sql', 'original', 'window'),
    'b-legacy': (MAIN, 'g1', 'original', 'window'),
    'c-inherited': (MAIN, 'g1', 'combined', 'window'),
    'd-fused': (MAIN, 'g1', 'fact_fused', 'window'),
    'a-query': (SQL, 'g0-sql', 'original', 'queries'),
    'e-query': (MAIN, 'g1', 'fact_fused', 'queries'),
}

def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()

def now():
    return datetime.datetime.now(datetime.timezone.utc).isoformat()

plan = []
for case, concurrency in [('distributed', 24), ('hotspot', 24), ('distributed', 4),
                          ('hotspot', 4), ('distributed', 12), ('hotspot', 12)]:
    arms = ['a-sql', 'b-legacy', 'd-fused']
    if (case, concurrency) == ('distributed', 24):
        arms = ['a-sql', 'b-legacy', 'c-inherited', 'd-fused', 'a-query', 'e-query']
    for repeat in [1, 2, 3]:
        order = arms if repeat == 1 else list(reversed(arms)) if repeat == 2 else arms[2:] + arms[:2]
        for arm in order:
            plan.append({'arm': arm, 'case': case, 'concurrency': concurrency, 'repeat': repeat,
                         'label': f'd12-v2-{arm}-{case}-c{concurrency}-r{repeat}'})
plan = [item for item in plan if item["case"] == "distributed" and item["concurrency"] == 24]
assert len(plan) == 18
COHORT.mkdir(parents=True, exist_ok=True)
lease = (COHORT / 'controller.lock').open('a+')
fcntl.flock(lease, fcntl.LOCK_EX | fcntl.LOCK_NB)
lease.seek(0); lease.truncate(); lease.write(str(os.getpid()) + '\n'); lease.flush()
state_path = COHORT / 'state.json'
if state_path.exists():
    state = json.loads(state_path.read_text())
    assert state['plan'] == plan, 'refuse replacing an existing different plan'
else:
    state = {'created_at': now(), 'status': 'preparing', 'completed': [], 'negative': [],
             'plan': plan, 'active': None, 'required_windows': len(plan), 'supply': 32000}

runner = COHORT / 'frozen-run-window.py'
source_runner = MAIN / 'scripts/experiments/interaction-a0/diagnostics/run-window.py'
if not runner.exists():
    runner.write_bytes(source_runner.read_bytes())
freeze = json.loads(FREEZE.read_text())
state['runtime_freeze_sha256'] = digest(FREEZE)
state['runner_sha256'] = digest(runner)
state['plan_sha256'] = hashlib.sha256(json.dumps(plan, sort_keys=True).encode()).hexdigest()

def save():
    state['updated_at'] = now()
    temporary = state_path.with_suffix('.tmp')
    temporary.write_text(json.dumps(state, ensure_ascii=False, indent=2) + '\n')
    temporary.replace(state_path)

def verify_runtime(root):
    for name, expected in freeze['files'].items():
        assert digest(root / name) == expected, f'runtime source changed: {root / name}'
    budget = MAIN / 'docs/feature/interaction/roadmap/async-reaction-stats-a0/evidence/decision-budget-v1.json'
    assert digest(budget) == freeze['decision_budget_v1_sha256'], 'old decision budget changed'

save()
with (COHORT / 'controller.log').open('a') as log:
    for item in plan:
        if item['label'] in state['completed']:
            continue
        while (COHORT / 'pause.flag').exists():
            state.update(status='waiting_at_boundary', active=None, next=item['label'])
            save()
            time.sleep(1)
        verify_runtime(MAIN)
        root, group, variant, checkout = ARMS[item['arm']]
        state.update(status='running', active=item['label'], next=None)
        save()
        command = ['python3', str(runner), '--group', group, '--variant', variant,
                   '--checkout', checkout, '--profile', 'v2', '--case', item['case'],
                   '--concurrency', str(item['concurrency']), '--requests', '32000',
                   '--window-ms', '30000', '--label', item['label']]
        log.write(now() + ' START ' + item['label'] + '\n'); log.flush()
        result = subprocess.run(command, cwd=root, stdout=log, stderr=subprocess.STDOUT)
        run = root / '.playwright/interaction-a0/diagnostics' / item['label']
        manifest = json.loads((run / 'manifest.json').read_text())
        report = json.loads((run / 'report.ndjson').read_text()) if (run / 'report.ndjson').exists() else {}
        negative = manifest.get('acceptance_status') == 'negative_background_result'
        if result.returncode not in [0, 2] or report.get('foreground_validation', {}).get('status') != 'passed':
            state.update(status='stopped_invalid_foreground_or_preparation', failure=item,
                         exit_code=result.returncode)
            save(); raise SystemExit(1)
        if result.returncode == 2 and not negative:
            state.update(status='stopped_unclassified_runner_error', failure=item)
            save(); raise SystemExit(1)
        verify_runtime(root)
        summary = subprocess.run(['python3', str(MAIN / 'scripts/experiments/interaction-a0/summarize-baseline.py'),
                                  str(run), '--output', str(run / 'summary.json'), '--include-negative'],
                                 cwd=MAIN, stdout=log, stderr=subprocess.STDOUT)
        if summary.returncode:
            state.update(status='stopped_summary_validation_failed', failure=item)
            save(); raise SystemExit(summary.returncode)
        state['completed'].append(item['label'])
        if negative:
            state['negative'].append(item['label'])
        state.update(active=None, last_finished=now())
        save()
        log.write(now() + ' FINISH ' + item['label'] + '\n'); log.flush()
    state.update(status='complete_with_negative_results' if state['negative'] else 'complete', active=None)
    save()
print(json.dumps({'status': state['status'], 'completed': len(state['completed'])}), flush=True)
