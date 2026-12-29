#!/usr/bin/env python3
"""汇总修正长期请求进程消息回收后的原始样本，保留旧r2证据。"""
import hashlib
import json
import math
from pathlib import Path

root = Path(__file__).resolve().parents[3]
folder = root / '.playwright/interaction-a0'
prefix = folder / 'sustainable-r3'
report = json.loads(prefix.with_suffix('.json').read_text())
controller = json.loads((folder / 'sustainable-r3-controller.json').read_text())
assert controller['status'] == 'complete'
readback = json.loads(Path(str(prefix) + '.json.readback.json').read_text())
assert readback['exact_set_match']
attempts = [json.loads(line) for line in Path(report['trace']).read_text().splitlines()]
first = report['first_request_started_us']
blocks = []
for block in range(3):
    rows = [row for row in attempts if block * 100_000_000 <= row['started_us'] - first < (block + 1) * 100_000_000]
    times = sorted(row['finished_us'] - row['started_us'] for row in rows)
    blocks.append({'block': block, 'requests_started': len(rows), 'started_per_second': len(rows) / 100,
                   'p95_request_ms': times[math.ceil(len(times) * .95) - 1] / 1000})
artifacts = []
for path in [prefix.with_suffix('.json'), prefix.with_suffix('.log'), Path(report['trace']),
             Path(str(prefix) + '.json.readback.json'), folder / 'sustainable-r3-readback.log',
             folder / 'sustainable-r3-method.json', folder / 'sustainable-r3-sources.json',
             folder / 'sustainable-r3-controller.json']:
    artifacts.append({'path': str(path.relative_to(root)), 'sha256': hashlib.sha256(path.read_bytes()).hexdigest()})
result = {key: report[key] for key in ['duration_us', 'totals', 'confirmed_in_window', 'changes_per_second',
          'blocks', 'persistent_growth_detected', 'drain_observed_us', 'drain_completed_us', 'final_pending',
          'baseline_ledger', 'final_ledger', 'final_facts', 'final_stats', 'domain_failures', 'oban_jobs_with_errors']}
result.update(status='corrected_sample_passed', seed=4804, test_seconds=312.7,
              samples=len(report['samples']), max_pending_units=max(row['pending_units'] for row in report['samples']),
              max_oldest_upper_ms=max(row['oldest_upper_ms'] for row in report['samples']),
              foreground_blocks=blocks, foreground_block_origin='first actual request start; 100-second bins',
              mailbox_counts=sorted(set(row['mailbox_messages'] for row in report['lane_results'])),
              exact_readback=readback, artifacts=artifacts,
              previous='sustainable-result.json retains r2; its throughput and falling trend are excluded from architecture capacity evidence',
              limitations=[report['scope'], report['sampling'], report['trend_rule'],
                           '单轮修正样本未复现先前下降，不把跨轮差值全部归因于消息回收；不是独立唯一用户持续增长或全业务容量。'])
dest = root / 'docs/feature/interaction/roadmap/async-reaction-stats-a0/evidence/sustainable-corrected-result.json'
dest.write_text(json.dumps(result, ensure_ascii=False, indent=2) + '\n')
print(json.dumps({'changes_per_second': result['changes_per_second'], 'blocks': blocks, 'mailbox': result['mailbox_counts']}, ensure_ascii=False))
