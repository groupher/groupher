#!/usr/bin/env python3
"""冻结的一小时逻辑积压：矩阵边界独占、原始证据留存、结束清空自有测试库。"""
import argparse
import datetime
import hashlib
import json
import os
import re
from pathlib import Path
import subprocess
import time

root = Path(__file__).resolve().parents[3]
folder = root / '.playwright/interaction-a0'
parser = argparse.ArgumentParser()
parser.add_argument('--label', default='outage-r1')
args = parser.parse_args()
label = args.label
if not re.fullmatch(r'[a-z0-9-]+', label):
    raise SystemExit('实验标签只能使用小写字母、数字与横线')
state_path = folder / (label + '-controller.json')
flag = folder / 'baseline-matrix/pause.flag'
matrix_path = folder / 'comparison-matrix-p3/state.json'
frozen = json.loads((matrix_path.parent / 'sources.json').read_text())
state = {'status': 'waiting_at_matrix_boundary', 'label': label, 'completed': []}


def save():
    state['at'] = datetime.datetime.now(datetime.timezone.utc).isoformat()
    state_path.write_text(json.dumps(state, ensure_ascii=False, indent=2) + '\n')


def check_sources():
    for checkout in [root, root.parents[1] / 'interaction-a0-g0-cost/groupher',
                     root.parents[1] / 'interaction-a0-g0-dev-control/groupher']:
        for path, digest in frozen.items():
            if hashlib.sha256((checkout / path).read_bytes()).hexdigest() != digest:
                raise RuntimeError('正式矩阵源码变化，拒绝混合采样')


def reset_database(log_name):
    with (folder / log_name).open('w') as log:
        for action in ['drop', 'create', 'migrate']:
            subprocess.run(['pnpm', 'devhub', 'db', action, '--target', 'test'], cwd=root,
                           stdout=log, stderr=subprocess.STDOUT, timeout=180, check=True)


if state_path.exists() or flag.exists():
    raise SystemExit('已有状态或边界预约，拒绝覆盖')
check_sources()
with flag.open('x') as file:
    file.write(label + '\n')
save()
acquired = False
try:
    deadline = time.monotonic() + 600
    while True:
        matrix = json.loads(matrix_path.read_text())
        if matrix['status'] == 'waiting_at_boundary':
            acquired = True
            break
        if matrix['status'] != 'running' or time.monotonic() > deadline:
            raise RuntimeError('未取得矩阵边界，拒绝访问测试库')
        time.sleep(.5)
    check_sources()
    sources = list(frozen) + ['backend/api/test/performance/interaction_a0/outage_recovery_test.exs',
                              'scripts/experiments/interaction-a0/test-response.exs',
                              'scripts/experiments/interaction-a0/run-outage.py',
                              'docs/feature/interaction/roadmap/async-reaction-stats-a0/evidence/decision-budget-v1.json']
    snapshots = folder / (label + '-sources')
    snapshots.mkdir()
    manifest = []
    for path in sources:
        content = (root / path).read_bytes()
        dest = snapshots / path.replace('/', '__')
        dest.write_bytes(content)
        manifest.append({'path': path, 'sha256': hashlib.sha256(content).hexdigest(), 'snapshot': str(dest)})
    (folder / (label + '-sources.json')).write_text(json.dumps(manifest, indent=2) + '\n')
    state.update(status='resetting_owned_test_database', matrix_boundary=matrix)
    save()
    reset_database(label + '-before-reset.log')
    env = os.environ | {'MIX_ENV': 'test', 'TEST_REF_ISOLATED': '1', 'A0_OUTAGE_RECOVERY': '1',
                        'A0_OUTAGE_REPORT': str(folder / (label + '.json')),
                        'SCENARIO_GRAPHQL_DIR': str(folder / 'graphql')}
    state['status'] = 'running'
    save()
    with (folder / (label + '.log')).open('w') as log:
        result = subprocess.run(['mix', 'test', 'test/performance/interaction_a0/outage_recovery_test.exs',
                                 '--include', 'performance'], cwd=root / 'backend/api', env=env,
                                stdout=log, stderr=subprocess.STDOUT, timeout=480)
    state['exit_code'] = result.returncode
    report_path = folder / (label + '.json')
    if not report_path.exists():
        raise RuntimeError('测试未产生恢复报告，不能判定预算')
    report = json.loads(report_path.read_text())
    if report['source_events'] != 720_000 or report['hot_events'] != 712_800:
        raise RuntimeError('夹具与冻结预算不一致')
    check_sources()
    if any(hashlib.sha256((root / entry['path']).read_bytes()).hexdigest() != entry['sha256'] for entry in manifest):
        raise RuntimeError('实验源码变化')
    state.update(status='passed' if result.returncode == 0 else 'negative_observation_recorded',
                 completed=['recovery_observation'], report=str(report_path))
    save()
except Exception as error:
    state.update(status='failed', error=str(error))
    save()
    raise
finally:
    if acquired:
        reset_database(label + '-after-reset.log')
        state['owned_fixture_cleanup'] = 'public devhub test database reset completed'
        save()
    flag.unlink(missing_ok=True)
