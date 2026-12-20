#!/usr/bin/env python3
"""仅执行已经冻结的核心 S/A 接受矩阵；一旦计时开始，窗口不可替换。"""
import argparse
import datetime
import hashlib
import json
from pathlib import Path
import subprocess
import shutil
import sys

MAIN = Path('/Users/xieyiming/.codex/worktrees/interaction-async-a0/groupher')
SYNC = Path('/Users/xieyiming/.codex/worktrees/interaction-a0-g0-cost/groupher')
ROOTS = {'S': SYNC, 'A': MAIN}
SHAS = {'S': 'b5735d3480f34c03f8edbb059f00a01a2c96c2e1',
        'A': '27025a9753034cdaa73a4b31097c2248b8844998'}
BASE = Path('scripts/experiments/interaction-a0')
TEST = Path('backend/api/test/performance/interaction_a0/core_architecture')
DOC = MAIN / 'docs/feature/interaction/roadmap/async-reaction-stats-a0'
BUDGET = 'efdb29345b56cb80872ea8437e8e1df5c13e97da79e47d52ee4d66000e88f1c7'
PLAN = [('hotspot', 1, 'S'), ('hotspot', 1, 'A'),
        ('distributed', 1, 'A'), ('distributed', 1, 'S'),
        ('hotspot', 2, 'A'), ('hotspot', 2, 'S'),
        ('distributed', 2, 'S'), ('distributed', 2, 'A'),
        ('hotspot', 3, 'S'), ('hotspot', 3, 'A'),
        ('distributed', 3, 'A'), ('distributed', 3, 'S')]

def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()

def snapshot():
    result = {}
    for group, root in ROOTS.items():
        head = subprocess.check_output(['git', 'rev-parse', 'HEAD'], cwd=root, text=True).strip()
        if head != SHAS[group]:
            raise RuntimeError('base SHA mismatch: ' + group)
        patch = subprocess.check_output(['git', 'diff', 'HEAD', '--', 'backend/api'], cwd=root)
        if patch:
            raise RuntimeError('unexpected tracked production/test changes: ' + group)
        paths = list((root / BASE / 'core-architecture').glob('*.exs'))
        paths += list((root / BASE / 'core-architecture').glob('*.py'))
        paths += list((root / TEST).glob('*.exs'))
        paths += [root / BASE / name for name in ['runtime.exs', 'cost.exs', 'boundary.exs',
                 'boundary-background.exs', 'boundary-failures.exs', 'prior-state.exs']]
        paths += [root / BASE / 'diagnostics' / name for name in ['state.exs', 'bulk-readback.exs', 'capture.exs']]
        paths += [root / '.playwright/interaction-a0/graphql' / name for name in ['UpvotePost.graphql','UndoUpvotePost.graphql']]
        claim = root / 'local/dev-hub/config/database-target.json'
        paths.append(claim)
        result[group] = {'root': str(root), 'sha': head, 'tracked_api_patch_sha256': hashlib.sha256(patch).hexdigest(),
                         'database': json.loads(claim.read_text())['targets']['test']['database'],
                         'files': {str(p.relative_to(root)): digest(p) for p in paths}}
    if result['S']['database'] == result['A']['database']:
        raise RuntimeError('database isolation failed')
    if digest(DOC / 'evidence/decision-budget-v1.json') != BUDGET:
        raise RuntimeError('budget drift')
    return result

def save(path, obj):
    temp = path.with_suffix('.tmp')
    temp.write_text(json.dumps(obj, indent=2, ensure_ascii=False) + '\n')
    temp.replace(path)

def run():
    parser = argparse.ArgumentParser()
    parser.add_argument('--tag', required=True)
    parser.add_argument('--freeze', action='store_true')
    opts = parser.parse_args()
    directory = MAIN / '.playwright/interaction-a0/core-architecture' / opts.tag
    frozen = directory / 'contract.json'
    if opts.freeze:
        directory.mkdir(parents=True, exist_ok=False)
        plan = [{'index': i, 'case': case, 'round': rnd, 'group': group,
                 'label': f'core-{opts.tag}-{i:02}-{case}-{group.lower()}'}
                for i, (case, rnd, group) in enumerate(PLAN, 1)]
        sources = snapshot()
        for group, spec in sources.items():
            for name in spec['files']:
                destination = directory / 'source-snapshots' / group / name
                destination.parent.mkdir(parents=True, exist_ok=True)
                shutil.copyfile(ROOTS[group] / name, destination)
        save(frozen, {'sources': sources, 'budget': BUDGET, 'windows': plan,
                      'parameters': {'requests': 32000, 'window_ms': 30000, 'concurrency': 24,
                      'warmup': 64, 'foreground_pool': 20, 'background_pool': 2,
                      'notifier': 1, 'fixture': 'prior_state', 'checkout': 'queries',
                      'cost': True, 'target_count': {'hotspot': 1, 'distributed': 64},
                      'entry': 'Plug GraphQL', 'mix': '50% add / 50% remove per target'}})
        print(frozen)
        return
    if not (directory / 'p0-approved.json').exists():
        raise RuntimeError('P0 approval evidence missing')
    contract = json.loads(frozen.read_text())
    if contract['sources'] != snapshot():
        raise RuntimeError('source drift before first window')
    state_path = directory / 'state.json'
    if state_path.exists():
        raise RuntimeError('existing matrix state; manual inspection required before any resume')
    state = {'status': 'running', 'windows': []}
    save(state_path, state)
    for row in contract['windows']:
        if snapshot() != contract['sources']:
            state['status'] = 'source_drift'
            save(state_path, state)
            return 2
        group = row['group']
        root = ROOTS[group]
        run_dir = root / '.playwright/interaction-a0/core-architecture' / row['label']
        record = {**row, 'directory': str(run_dir), 'status': 'preparing'}
        state['windows'].append(record)
        save(state_path, state)
        cmd = [sys.executable, str(BASE / 'core-architecture/run-window.py'), '--group',
               'g0-sql' if group == 'S' else 'g4', '--case', row['case'], '--concurrency', '24',
               '--requests', '32000', '--window-ms', '30000', '--label', row['label'],
               '--checkout', 'queries', '--variant', 'original' if group == 'S' else 'fact_fused', '--cost']
        print(f"window {row['index']}/12 {row['case']} {group}", flush=True)
        with (directory / f"{row['index']:02}.log").open('w') as log:
            rc = subprocess.run(cmd, cwd=root, stdout=log, stderr=subprocess.STDOUT).returncode
        started = (run_dir / 'report.ndjson.started').exists()
        report_path = run_dir / 'report.ndjson'
        record.update({'exit_code': rc, 'formal_started': started})
        report = json.loads(report_path.read_text().splitlines()[0]) if report_path.exists() else {}
        valid_foreground = report.get('foreground_validation', {}).get('status') == 'passed'
        valid_stats = report.get('stats_validation', {}).get('status') == 'passed'
        async_evidence = report.get('async_evidence') or {}
        bg = (report.get('background_validation') or {}).get('status')
        valid = started and valid_foreground
        if group == 'A':
            valid = valid and async_evidence.get('event_identity_valid') is True
            if bg == 'passed':
                valid = valid and valid_stats and async_evidence.get('preview_valid') is True
        else:
            valid = valid and valid_stats
            if bg == 'passed':
                valid = valid and all(p['valid'] for p in report.get('native_preview', []))
        record['status'] = 'recorded' if valid else 'invalid'
        if not valid:
            state['status'] = 'stopped_invalid_window'
            save(state_path, state)
            return 2
        save(state_path, state)
        print(f"recorded {row['index']}/12, exit={rc}, background={bg}", flush=True)
    state['status'] = 'complete'
    save(state_path, state)

if __name__ == '__main__':
    raise SystemExit(run())
