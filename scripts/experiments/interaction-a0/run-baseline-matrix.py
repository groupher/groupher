#!/usr/bin/env python3
"""串行、交错执行两个历史版本基线；已有未结束窗口一律停止，不自动重启。"""
import datetime
import json
from pathlib import Path
import subprocess
import time

main = Path('/Users/xieyiming/.codex/worktrees/interaction-async-a0/groupher')
roots = {'g0-dev': main, 'g0-sql': Path('/Users/xieyiming/.codex/worktrees/interaction-a0-g0-sql/groupher')}
state_dir = main / '.playwright/interaction-a0/baseline-matrix'
state_dir.mkdir(parents=True, exist_ok=True)
state_path = state_dir / 'state.json'
state = {'scope': 'G0 historical baselines only; no G1-G4 acceptance', 'completed': [], 'status': 'running'}
for case in ['hotspot', 'distributed']:
    for concurrency in [4, 12, 24]:
        for repeat in [1, 2, 3]:
            order = ['g0-dev', 'g0-sql'] if repeat != 2 else ['g0-sql', 'g0-dev']
            for group in order:
                label = f'{group}-{case}-c{concurrency}-r{repeat}'
                root = roots[group]
                run = root / '.playwright/interaction-a0' / label
                if run.exists():
                    manifest_path = run / 'manifest.json'
                    if not manifest_path.exists():
                        raise SystemExit(f'已有目录缺少 manifest，保留现场：{run}')
                    manifest = json.loads(manifest_path.read_text())
                    if manifest.get('exit_code') != 0:
                        raise SystemExit(f'已有窗口未成功完成，保留现场：{run}')
                else:
                    # 新测试只在窗口之间运行，不能打断或污染正在采样的窗口。
                    while (state_dir / 'pause.flag').exists():
                        state.update({'status': 'waiting_at_boundary', 'next': label})
                        state_path.write_text(json.dumps(state, indent=2) + '\n')
                        time.sleep(.25)
                    state['status'] = 'running'
                    state.update({'active': label, 'root': str(root), 'started_at': datetime.datetime.now(datetime.timezone.utc).isoformat()})
                    state_path.write_text(json.dumps(state, indent=2) + '\n')
                    result = subprocess.run(['python3', str(main / 'scripts/experiments/interaction-a0/run-baseline.py'), '--case', case, '--concurrency', str(concurrency), '--label', label], cwd=root)
                    if result.returncode:
                        state.update({'status': 'failed', 'exit_code': result.returncode})
                        state_path.write_text(json.dumps(state, indent=2) + '\n')
                        raise SystemExit(result.returncode)
                result = subprocess.run(['python3', str(main / 'scripts/experiments/interaction-a0/summarize-baseline.py'), str(run), '--output', str(run / 'summary.json')], cwd=main)
                if result.returncode:
                    raise SystemExit(result.returncode)
                state['completed'].append(label)
                state_path.write_text(json.dumps(state, indent=2) + '\n')
state.update({'status': 'complete', 'active': None})
state_path.write_text(json.dumps(state, indent=2) + '\n')
