#!/usr/bin/env python3
"""当前领域失败凭证版本的三种千次成本；矩阵边界独占测试，不重跑未改的原版。"""
import datetime
import hashlib
import json
from pathlib import Path
import subprocess
import time

root = Path(__file__).resolve().parents[3]
folder = root / '.playwright/interaction-a0'
state_path = folder / 'whole-cost-progress-r1-state.json'
flag = folder / 'baseline-matrix/pause.flag'
matrix_path = folder / 'comparison-matrix-p3/state.json'
if state_path.exists():
    raise SystemExit('拒绝覆盖已有成本补测')
files = ['scripts/experiments/interaction-a0/' + name for name in
         ['runtime.exs', 'boundary.exs', 'boundary-background.exs', 'boundary-failures.exs',
          'prior-state.exs', 'cost.exs', 'run-full-cost.py', 'run-progress-cost.py', 'summarize-full-cost.py']]
files += ['backend/api/test/performance/interaction_a0/full_cost_test.exs']
frozen = {path: hashlib.sha256((root / path).read_bytes()).hexdigest() for path in files}
state = {'status': 'waiting_for_sustainable_to_release_boundary', 'sources': frozen, 'completed': [],
         'scope': '当前失败凭证版G4的三种千次成本，每种一轮；不冒充与旧G0-sql同时交错配对，旧原版结果另列。'}


def save():
    state['updated_at'] = datetime.datetime.now(datetime.timezone.utc).isoformat()
    state_path.write_text(json.dumps(state, ensure_ascii=False, indent=2) + '\n')


save()
deadline = time.monotonic() + 1200
while True:
    prior = json.loads((folder / 'sustainable-r3-controller.json').read_text())
    if prior['status'] in ['complete', 'failed'] and not flag.exists():
        break
    if time.monotonic() > deadline:
        state.update(status='reservation_timeout')
        save()
        raise SystemExit('补测未释放边界，拒绝并行压测')
    time.sleep(.5)
with flag.open('x') as file:
    file.write('whole-cost-progress-r1\n')
try:
    state.update(status='waiting_at_matrix_boundary', prior_sustainable_status=prior['status'])
    save()
    while json.loads(matrix_path.read_text())['status'] != 'waiting_at_boundary':
        status = json.loads(matrix_path.read_text())['status']
        if status != 'running' or time.monotonic() > deadline:
            raise RuntimeError('未取得矩阵边界，拒绝执行')
        time.sleep(.5)
    for case in ['hotspot', 'distributed', 'mixed']:
        if any(hashlib.sha256((root / path).read_bytes()).hexdigest() != digest for path, digest in frozen.items()):
            raise RuntimeError('成本源码变化，拒绝混用版本')
        label = f'whole-cost-progress-g4-{case}-1000-r1'
        state.update(status='running', active=label)
        save()
        result = subprocess.run(['python3', str(root / 'scripts/experiments/interaction-a0/run-full-cost.py'),
                                 '--group', 'g4', '--case', case, '--requests', '1000',
                                 '--concurrency', '4', '--label', label], cwd=root, timeout=1200)
        manifest_path = folder / label / 'manifest.json'
        manifest = json.loads(manifest_path.read_text())
        if manifest['status'] not in ['complete', 'complete_with_background_errors',
                                      'complete_with_domain_retries', 'measured_background_failure']:
            raise RuntimeError('成本采集失败，保留现场：' + manifest['status'])
        state['completed'].append({'label': label, 'status': manifest['status'], 'manifest': str(manifest_path)})
        save()
    state.update(status='finished_observations', active=None)
    save()
    result = subprocess.run(['python3', str(root / 'scripts/experiments/interaction-a0/summarize-full-cost.py'),
                             '--state', str(state_path), '--expected', '3', '--output',
                             'docs/feature/interaction/roadmap/async-reaction-stats-a0/evidence/whole-cost-progress-result.json'], cwd=root)
    if result.returncode:
        raise RuntimeError('成本汇总失败')
except Exception as error:
    state.update(status='failed', error=str(error))
    save()
    raise
finally:
    flag.unlink(missing_ok=True)
