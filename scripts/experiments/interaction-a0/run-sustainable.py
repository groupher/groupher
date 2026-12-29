#!/usr/bin/env python3
"""在正式矩阵边界串行补测请求消息回收，保留旧样本及原有预算。"""
import datetime
import hashlib
import json
import os
from pathlib import Path
import subprocess
import time

root = Path(__file__).resolve().parents[3]
folder = root / '.playwright/interaction-a0'
label = 'sustainable-r3'
state_path = folder / (label + '-controller.json')
flag = folder / 'baseline-matrix/pause.flag'
matrix_path = folder / 'comparison-matrix-p3/state.json'
frozen = json.loads((matrix_path.parent / 'sources.json').read_text())
controls = [root, root.parents[1] / 'interaction-a0-g0-cost/groupher',
            root.parents[1] / 'interaction-a0-g0-dev-control/groupher']


def check_frozen():
    for checkout in controls:
        for path, digest in frozen.items():
            if hashlib.sha256((checkout / path).read_bytes()).hexdigest() != digest:
                raise RuntimeError('正式矩阵源码变化，拒绝补测')


state = {'status': 'waiting_at_matrix_boundary', 'label': label}


def save():
    state['updated_at'] = datetime.datetime.now(datetime.timezone.utc).isoformat()
    state_path.write_text(json.dumps(state, indent=2) + '\n')


if state_path.exists() or flag.exists():
    raise SystemExit('已有补测状态或边界预约，拒绝覆盖')
check_frozen()
flag.write_text('sustainable-r3 response-mailbox correction\n')
save()
try:
    deadline = time.monotonic() + 600
    while True:
        matrix = json.loads(matrix_path.read_text())
        if matrix['status'] == 'waiting_at_boundary':
            break
        if matrix['status'] != 'running' or time.monotonic() > deadline:
            raise RuntimeError('未取得矩阵边界，不运行数据库实验')
        time.sleep(.5)
    check_frozen()
    old = json.loads((folder / 'sustainable-r2-sources.json').read_text())
    sources = [entry['path'] for entry in old['sources']] + [
        'scripts/experiments/interaction-a0/test-response.exs',
        'scripts/experiments/interaction-a0/test-response-probe.exs',
        'scripts/experiments/interaction-a0/run-sustainable.py',
        'scripts/experiments/interaction-a0/sustainable-readback.exs',
    ]
    snapshots = folder / (label + '-sources')
    snapshots.mkdir()
    manifest = []
    for path in sources:
        content = (root / path).read_bytes()
        dest = snapshots / path.replace('/', '__')
        dest.write_bytes(content)
        manifest.append({'path': path, 'sha256': hashlib.sha256(content).hexdigest(),
                         'snapshot': str(dest)})
    (folder / (label + '-sources.json')).write_text(json.dumps(manifest, indent=2) + '\n')
    method = json.loads((folder / 'sustainable-r2-method.json').read_text())
    method.update(frozen_before_run=datetime.datetime.now(datetime.timezone.utc).isoformat(),
                  correction='仅回收每次当前连接的响应消息；记录每个lane最终邮箱长度。原r2保留，不归因其速率下滑；数值方法及预算不变。')
    (folder / (label + '-method.json')).write_text(json.dumps(method, ensure_ascii=False, indent=2) + '\n')
    env = os.environ.copy()
    env.update(MIX_ENV='test', TEST_REF_ISOLATED='1', A0_SUSTAINABLE='1',
               A0_SUSTAINABLE_REPORT=str(folder / (label + '.json')),
               SCENARIO_GRAPHQL_DIR=str(folder / 'graphql'))
    state.update(status='running', matrix_boundary=matrix)
    save()
    with (folder / (label + '.log')).open('w') as log:
        result = subprocess.run(['mix', 'test', 'test/performance/interaction_a0/sustainable_test.exs',
                                 '--include', 'performance'], cwd=root / 'backend/api', env=env,
                                stdout=log, stderr=subprocess.STDOUT, timeout=480)
    state['test_exit_code'] = result.returncode
    if result.returncode:
        raise RuntimeError('补测失败，保留报告与日志')
    report = json.loads((folder / (label + '.json')).read_text())
    if report['configured_input_us'] != 300_000_000 or len(report['lane_results']) != 24:
        raise RuntimeError('补测产物不完整')
    with (folder / (label + '-readback.log')).open('w') as log:
        result = subprocess.run(['mix', 'run', str(root / 'scripts/experiments/interaction-a0/sustainable-readback.exs')],
                                cwd=root / 'backend/api', env=env, stdout=log,
                                stderr=subprocess.STDOUT, timeout=60)
    if result.returncode:
        raise RuntimeError('独立集合读回失败')
    check_frozen()
    for entry in manifest:
        if hashlib.sha256((root / entry['path']).read_bytes()).hexdigest() != entry['sha256']:
            raise RuntimeError('补测期间源码变化')
    state.update(status='complete', mailbox_max=max(lane['mailbox_messages'] for lane in report['lane_results']))
    save()
except Exception as error:
    state.update(status='failed', error=str(error))
    save()
    raise
finally:
    flag.unlink(missing_ok=True)
