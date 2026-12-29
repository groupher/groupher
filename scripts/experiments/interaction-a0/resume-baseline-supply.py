#!/usr/bin/env python3
"""保留供给耗尽现场，以统一 36000 条供给重做分散并发 12/24 对照。"""
import datetime
import json
from pathlib import Path
import subprocess
import time

main = Path('/Users/xieyiming/.codex/worktrees/interaction-async-a0/groupher')
roots = {'g0-dev': main, 'g0-sql': Path('/Users/xieyiming/.codex/worktrees/interaction-a0-g0-sql/groupher')}
folder = main / '.playwright/interaction-a0/baseline-matrix'
path = folder / 'state.json'
original = json.loads((folder / 'state-profile12000.json').read_text())
if original.get('exit_code') != 2 or original['active'] != 'g0-sql-distributed-c12-r1':
    raise SystemExit('不符合已核实的供给耗尽现场')
state = {'scope': 'historical baselines only; distributed c12/c24 repeat with equal 36000 fixture supply',
         'completed': [x for x in original['completed'] if 'distributed-c12' not in x],
         'prior_extra_window': 'g0-dev-distributed-c12-r1 is valid but not paired with new supply profile',
         'invalid': ['g0-sql-distributed-c12-r1'], 'status': 'running', 'supply': 36000}

def save():
    temporary = path.with_suffix('.tmp')
    temporary.write_text(json.dumps(state, indent=2) + '\n')
    temporary.replace(path)

for concurrency in [12, 24]:
    for repeat in [1, 2, 3]:
        order = ['g0-dev', 'g0-sql'] if repeat != 2 else ['g0-sql', 'g0-dev']
        for group in order:
            label = f'{group}-distributed-c{concurrency}-s36000-r{repeat}'
            root = roots[group]
            run = root / '.playwright/interaction-a0' / label
            if run.exists():
                manifest = json.loads((run / 'manifest.json').read_text())
                if manifest.get('exit_code') != 0:
                    raise SystemExit(f'已有窗口未成功结束，不自动重启：{run}')
            else:
                while (folder / 'pause.flag').exists():
                    state.update({'status': 'waiting_at_boundary', 'next': label})
                    save()
                    time.sleep(.25)
                state.update({'status': 'running', 'active': label, 'root': str(root), 'started_at': datetime.datetime.now(datetime.timezone.utc).isoformat()})
                save()
                result = subprocess.run(['python3', str(main / 'scripts/experiments/interaction-a0/run-baseline.py'), '--case', 'distributed', '--concurrency', str(concurrency), '--requests', '36000', '--label', label], cwd=root)
                if result.returncode:
                    state.update({'status': 'failed', 'exit_code': result.returncode})
                    save()
                    raise SystemExit(result.returncode)
            result = subprocess.run(['python3', str(main / 'scripts/experiments/interaction-a0/summarize-baseline.py'), str(run), '--output', str(run / 'summary.json')], cwd=main)
            if result.returncode:
                state.update({'status': 'failed', 'exit_code': result.returncode})
                save()
                raise SystemExit(result.returncode)
            state['completed'].append(label)
            save()
state.update({'status': 'complete', 'active': None})
save()
