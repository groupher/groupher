#!/usr/bin/env python3
"""从已完成的固定三轮热点对照提取指标；不补零，不把负面后台结果算通过。"""
import argparse
import hashlib
import json
from pathlib import Path
import statistics

parser = argparse.ArgumentParser()
parser.add_argument('--concurrency', type=int, required=True)
args = parser.parse_args()
root = Path(__file__).resolve().parents[3]
controls = {'g0-dev': root.parents[1] / 'interaction-a0-g0-dev-control/groupher',
            'g0-sql': root.parents[1] / 'interaction-a0-g0-cost/groupher'}
groups = ['g0-dev', 'g0-sql', 'g1', 'g2', 'g3', 'g4']
rows = []
for repeat in [1, 2, 3]:
    for group in groups:
        path = controls.get(group, root) / f'.playwright/interaction-a0/p3-{group}-hotspot-c{args.concurrency}-r{repeat}/summary.json'
        summary = json.loads(path.read_text())
        row = summary['rows'][0]
        assert row['foreground_validation']['status'] == 'passed'
        rows.append({'repeat': repeat, 'group': group, 'changes_per_second': row['changes_per_second'],
                     'p95_ms': row['latency_all_sent_including_drain']['total_us']['p95_ms'],
                     'p99_ms': row['latency_all_sent_including_drain']['total_us']['p99_ms'],
                     'background_drain_us': row.get('background_drain_us'),
                     'background_validation': row.get('background_validation'),
                     'jobs_validation': row.get('jobs_validation'),
                     'native_event_acknowledgements': row.get('native_event_acknowledgements'),
                     'raw_summary': str(path), 'sha256': hashlib.sha256(path.read_bytes()).hexdigest()})
medians = {group: statistics.median(r['changes_per_second'] for r in rows if r['group'] == group)
           for group in groups}
ratios = {}
for baseline in ['g0-dev', 'g0-sql']:
    ratios[baseline] = [next(r['changes_per_second'] for r in rows if r['repeat'] == repeat and r['group'] == 'g4') /
                        next(r['changes_per_second'] for r in rows if r['repeat'] == repeat and r['group'] == baseline)
                        for repeat in [1, 2, 3]]
result = {'status': 'three_paired_foreground_rounds_recorded', 'concurrency': args.concurrency,
          'rows': rows, 'median_changes_per_second': medians, 'g4_paired_ratios': ratios,
          'scope': '已完成热点窗口的中途摘要，不替代完整矩阵或冻结c24门槛。延迟包含已发起且窗口后完成的请求；G1无可靠事件，无后台排空合同；G2仅事后事件排空，不是持续完整消费；G4未包含全部正式消费者；原版后台失败保持负面。'}
dest = root / f'docs/feature/interaction/roadmap/async-reaction-stats-a0/evidence/comparison-p3-hotspot-c{args.concurrency}-three-pairs.json'
dest.write_text(json.dumps(result, ensure_ascii=False, indent=2) + '\n')
print(json.dumps({'medians': medians, 'ratios': ratios}, indent=2))
