#!/usr/bin/env python3
"""仅接续未完成的分散/普通读矩阵；保留54热点窗和原预热失败，不混用加载版本。"""
import datetime
import hashlib
import json
from pathlib import Path
import subprocess
import time

root = Path(__file__).resolve().parents[3]
controls = {'g0-dev': root.parents[1] / 'interaction-a0-g0-dev-control/groupher',
            'g0-sql': root.parents[1] / 'interaction-a0-g0-cost/groupher'}
base = root / '.playwright/interaction-a0'
old_folder = base / 'comparison-matrix-p3'
old = json.loads((old_folder / 'state.json').read_text())
assert old['status'] == 'failed' and len(old['completed']) == 54
assert len(set(old['completed'])) == 54 and all('-hotspot-' in name for name in old['completed'])
old_hashes = json.loads((old_folder / 'sources.json').read_text())
changed = {'backend/api/test/performance/interaction_a0/comparison_load_test.exs',
           'scripts/experiments/interaction-a0/run-comparison.py'}
frozen = {path: hashlib.sha256((root / path).read_bytes()).hexdigest() for path in old_hashes}
assert {path for path in old_hashes if old_hashes[path] != frozen[path]} == changed
for checkout in controls.values():
    assert all(hashlib.sha256((checkout / path).read_bytes()).hexdigest() == digest for path, digest in frozen.items())
budget = root / 'docs/feature/interaction/roadmap/async-reaction-stats-a0/evidence/decision-budget-v1.json'
assert hashlib.sha256(budget.read_bytes()).hexdigest() == 'efdb29345b56cb80872ea8437e8e1df5c13e97da79e47d52ee4d66000e88f1c7'
folder = base / 'comparison-matrix-p4'
folder.mkdir(exist_ok=False)
(folder / 'sources.json').write_text(json.dumps(frozen, indent=2) + '\n')
snapshots = folder / 'source-snapshots'
snapshots.mkdir()
for path in frozen:
    (snapshots / path.replace('/', '__')).write_bytes((root / path).read_bytes())
(snapshots / 'controller.py').write_bytes(Path(__file__).read_bytes())
state = {'status': 'running', 'completed': [], 'negative_results': [], 'planned_windows': 108,
         'inherited_p3_hotspot_windows': old['completed'], 'supply': 16000,
         'runtime_profile': 'p3-ordinary-pools-consumer-progress',
         'load_profile': 'p4-serial-distributed-preparation',
         'scope': 'warmup/identity-template sequencing only; measured execution, runtime sources, pools, window, request documents and budget unchanged'}


def save():
    state['updated_at'] = datetime.datetime.now(datetime.timezone.utc).isoformat()
    path = folder / 'state.json'
    temporary = path.with_suffix('.tmp')
    temporary.write_text(json.dumps(state, ensure_ascii=False, indent=2) + '\n')
    temporary.replace(path)


save()
for case in ['distributed', 'hot_read']:
    for concurrency in [4, 12, 24]:
        for repeat in [1, 2, 3]:
            order = ['g0-dev', 'g0-sql', 'g1', 'g2', 'g3', 'g4']
            if repeat == 2:
                order.reverse()
            elif repeat == 3:
                order = order[3:] + order[:3]
            for group in order:
                label = f'p4-{group}-{case}-c{concurrency}-r{repeat}'
                while (base / 'baseline-matrix/pause.flag').exists():
                    state.update(status='waiting_at_boundary', next=label)
                    save()
                    time.sleep(.25)
                for checkout in [root, *controls.values()]:
                    if any(hashlib.sha256((checkout / path).read_bytes()).hexdigest() != digest for path, digest in frozen.items()):
                        state.update(status='source_changed', next=label)
                        save()
                        raise SystemExit(2)
                checkout = controls.get(group, root)
                state.update(status='running', active=label,
                             started_at=datetime.datetime.now(datetime.timezone.utc).isoformat())
                save()
                result = subprocess.run(['python3', str(root / 'scripts/experiments/interaction-a0/run-comparison.py'),
                                         '--group', group, '--case', case, '--concurrency', str(concurrency),
                                         '--requests', '16000', '--fixture', 'prior_state', '--label', label], cwd=checkout)
                run = checkout / '.playwright/interaction-a0' / label
                manifest_path = run / 'manifest.json'
                manifest = json.loads(manifest_path.read_text()) if manifest_path.exists() else {}
                negative = (manifest.get('measurement_status') == 'foreground_recorded'
                            and manifest.get('acceptance_status') == 'negative_background_result')
                if result.returncode == 0 or negative:
                    result = subprocess.run(['python3', str(root / 'scripts/experiments/interaction-a0/summarize-baseline.py'),
                                             str(run), '--output', str(run / 'summary.json')]
                                            + (['--include-negative'] if negative else []), cwd=root)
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
