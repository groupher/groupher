#!/usr/bin/env python3
"""汇总已结束基线的请求分位数；仅校验窗口完整性，不判定架构通过。"""
import argparse
import json
import math
from pathlib import Path

parser = argparse.ArgumentParser()
parser.add_argument('run', type=Path)
parser.add_argument('--output', type=Path, required=True)
parser.add_argument('--include-negative', action='store_true',
                    help='保留前台可核验、后台验收失败的完整窗口，不将其标为通过')
args = parser.parse_args()
manifest = json.loads((args.run / 'manifest.json').read_text())
negative = (manifest.get('measurement_status') == 'foreground_recorded'
            and manifest.get('acceptance_status') == 'negative_background_result')
if manifest.get('exit_code') != 0 and not (args.include_negative and negative):
    raise SystemExit('窗口尚未成功完成')
rows = []
for line in (args.run / 'report.ndjson').read_text().splitlines():
    row = json.loads(line)
    if negative and row.get('foreground_validation', {}).get('status') != 'passed':
        raise SystemExit('负面窗口缺少前台核验，不能作为完整窗口汇总')
    attempts = row.pop('attempts')
    sent = [a for a in attempts if isinstance(a.get('request_started_us'), int)]
    if len(sent) != row['started_count']:
        raise SystemExit('原始请求数量与汇总不一致')
    if row['window_ms'] < 30000 or row['pool_exhausted_before_deadline'] or row['unresolved_count']:
        raise SystemExit('窗口不足、供给提前耗尽或存在未解析结果')
    metrics = {}
    for field in ['total_us', 'elapsed_us', 'checkout_us', 'connection_setup_us']:
        values = sorted(a[field] for a in sent if isinstance(a.get(field), int))
        metrics[field] = {'count': len(values)}
        for name, percentile in [('p50_ms', .5), ('p95_ms', .95), ('p99_ms', .99)]:
            metrics[field][name] = values[max(0, math.ceil(len(values) * percentile) - 1)] / 1000 if values else None
    row['latency_all_sent_including_drain'] = metrics
    row['scope'] = 'report-only baseline; not an architecture acceptance decision'
    row['acceptance_status'] = 'negative_background_result' if negative else 'not_evaluated'
    row['source_sha'] = manifest['sha']
    row['tool_sha256'] = manifest['test_sha256']
    row['background'] = manifest['background']
    rows.append(row)
args.output.write_text(json.dumps({'manifest': manifest, 'rows': rows}, ensure_ascii=False, indent=2) + '\n')
print(f'{len(rows)} completed window(s) summarized')
