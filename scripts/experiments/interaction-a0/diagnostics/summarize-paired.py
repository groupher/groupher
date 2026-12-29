#!/usr/bin/env python3
"""仅汇总已核验的新窗口；不修改原A0预算或任何原始数据。"""
import argparse
import datetime
import hashlib
import json
import statistics
from pathlib import Path

parser = argparse.ArgumentParser()
parser.add_argument('--require-complete', action='store_true')
args = parser.parse_args()
MAIN = Path('/Users/xieyiming/.codex/worktrees/interaction-async-a0/groupher')
SQL = Path('/Users/xieyiming/.codex/worktrees/interaction-a0-g0-cost/groupher')
DOC = MAIN / 'docs/feature/interaction/roadmap/async-reaction-stats-a0/diagnostics'
state_path = MAIN / '.playwright/interaction-a0/diagnostics/cohort-v2/state.json'
state = json.loads(state_path.read_text())
freeze_path = DOC / 'evidence/runtime-freeze-v2.json'
freeze = json.loads(freeze_path.read_text())
sha = lambda p: hashlib.sha256(p.read_bytes()).hexdigest()
assert sha(freeze_path) == state['runtime_freeze_sha256']
assert sha(DOC.parent / 'evidence/decision-budget-v1.json') == freeze['decision_budget_v1_sha256']
documents = {n: sha(MAIN / '.playwright/interaction-a0/graphql' / n)
             for n in ['UpvotePost.graphql', 'UndoUpvotePost.graphql']}
labels = [item['label'] for item in state['plan']]
completed = state['completed']
assert len(set(labels)) == len(labels) == state['required_windows']
assert len(set(completed)) == len(completed) and set(completed) <= set(labels)
assert set(state['negative']) <= set(completed)
assert hashlib.sha256(json.dumps(state['plan'], sort_keys=True).encode()).hexdigest() == state['plan_sha256']
assert sha(state_path.parent / 'frozen-run-window.py') == state['runner_sha256']
complete = set(completed) == set(labels)
required = state['required_windows']
budget_ms = json.loads((DOC.parent / 'evidence/decision-budget-v1.json').read_text())['publication']['normal_stop_input_auto_drain_ms_max']


def background(row):
    validation = row.get('background_validation')
    observed = row.get('background_observed_us')
    drain = row.get('background_drain_us')
    acknowledgement = row.get('native_event_acknowledgements')
    if validation is None:
        status, budget = 'not_applicable', None
    elif validation['status'] == 'passed' and drain is not None:
        status = 'drained'
        # Observation begins after the deadline, foreground tail and snapshot.
        # A recorded drain exceeding budget proves failure; a shorter duration
        # cannot establish the complete stop-input-to-drain budget.
        budget = False if drain / 1000 > budget_ms else None
    elif validation['status'] == 'failed' and observed is not None and observed >= row['background_observation_limit_ms'] * 1000:
        status, budget = 'observation_timeout', False
    else:
        status, budget = 'error', None
    other_errors = []
    if row.get('jobs_validation', {}) and row['jobs_validation']['status'] != 'passed':
        other_errors.append('jobs_validation')
    if row.get('stats_validation', {}).get('status') == 'failed':
        other_errors.append('stats_validation')
    if acknowledgement and not acknowledgement['all_acknowledged'] and status != 'observation_timeout':
        other_errors.append('native_event_acknowledgements')
    return {
        'other_errors': other_errors,
        'status': status, 'validation': validation,
        'observation_ms': observed / 1000 if observed is not None else None,
        'observed_drain_ms': drain / 1000 if drain is not None else None,
        'stop_input_drain_ms': None,
        'stop_input_drain_lower_bound_ms': (
            observed / 1000 if status == 'observation_timeout'
            else drain / 1000 if drain is not None else None
        ),
        'foreground_tail_ms': max(0, row['drain_ms'] - row['window_ms']),
        'harness_tail_ms': max(0, row['harness_drain_ms'] - row['window_ms']),
        'end_backlog': row.get('end_backlog'), 'final_backlog': row.get('final_backlog'),
        'native_event_acknowledgements': acknowledgement,
        'jobs_validation': row.get('jobs_validation'),
        'stats_validation': row.get('stats_validation'),
        'normal_10s_budget_met': budget,
    }

# Regression fixture: elapsed observation is a lower bound, and timeout differs from no background.
fixture = {'background_validation': {'status': 'failed'}, 'background_observed_us': 60_001_000,
           'background_observation_limit_ms': 60_000, 'drain_ms': 30_100, 'window_ms': 30_000,
           'harness_drain_ms': 30_200}
assert background(fixture)['normal_10s_budget_met'] is False
assert background(fixture)['observed_drain_ms'] is None
assert background({**fixture, 'background_validation': None, 'background_observed_us': None})['status'] == 'not_applicable'
assert background({**fixture, 'background_validation': {'status': 'passed'}, 'background_drain_us': 500_000})['normal_10s_budget_met'] is None

rows = []
for item in state['plan']:
    if item['label'] not in state['completed']:
        continue
    root = SQL if item['arm'].startswith('a-') else MAIN
    run = root / '.playwright/interaction-a0/diagnostics' / item['label']
    manifest = json.loads((run / 'manifest.json').read_text())
    summary = json.loads((run / 'summary.json').read_text())
    assert summary['manifest'] == manifest
    assert manifest['experiment_sources'] == freeze['files']
    assert manifest['request_documents'] == documents
    assert manifest['pool_sizes'] == {'foreground': 20, 'background': 2, 'oban_notifier_connections': 1}
    assert manifest['per_window_empty_database']
    assert manifest['args']['requests'] == 32000 and manifest['args']['fixture'] == 'prior_state'
    r = summary['rows'][0]
    assert r['window_ms'] == 30000 and r['warmup_requests'] == 64
    assert r['distinct_article_targets'] == r['sent_distinct_article_targets'] == 64
    assert manifest['args']['label'] == item['label']
    assert manifest['root'] == str(root)
    assert manifest['sha'] == ('b5735d3480f34c03f8edbb059f00a01a2c96c2e1' if root == SQL else '27025a9753034cdaa73a4b31097c2248b8844998')
    assert manifest['args']['group'] == ('g0-sql' if root == SQL else 'g1')
    assert manifest['args']['profile'] == 'v2' and not manifest['args']['cost']
    assert manifest['args']['window_ms'] == 30000
    assert manifest['args']['case'] == item['case'] == 'distributed'
    assert manifest['args']['concurrency'] == item['concurrency'] == 24
    assert manifest['args']['checkout'] == ('queries' if item['arm'] in ['a-query', 'e-query'] else 'window')
    assert manifest['args']['variant'] == {'a-sql':'original','a-query':'original','b-legacy':'original','c-inherited':'combined','d-fused':'fact_fused','e-query':'fact_fused'}[item['arm']]
    assert (manifest.get('acceptance_status') == 'negative_background_result') == (item['label'] in state['negative'])
    assert r['foreground_validation']['status'] == 'passed'
    assert r['unresolved_count'] == r['failed_count'] == r['client_timeout_count'] == r['client_exit_count'] == 0
    assert not r['pool_exhausted_before_deadline']
    assert abs(r['changes_per_second'] - r['confirmed_changed_in_window'] / 30) < 1e-9
    metric = r['latency_all_sent_including_drain']
    before, after = r['d12_state_before'], r['d12_state_after']
    rows.append({**item, 'root': str(root), 'directory': str(run), 'manifest_sha256': sha(run / 'manifest.json'),
        'summary_sha256': sha(run / 'summary.json'), 'changes_per_second': r['changes_per_second'],
        'changed_in_window': r['confirmed_changed_in_window'], 'sent': r['started_count'],
        'request_total': metric['total_us'], 'dispatch': metric['elapsed_us'],
        'checkout': metric['checkout_us'], 'connection_setup': metric['connection_setup_us'],
        'outer_checkout': r['d12_outer_checkout'], 'checkout_scope': r.get('d12_checkout_metric_scope'),
        'background': background(r),
        'negative_background_result': manifest.get('acceptance_status') == 'negative_background_result',
        'vm_cpu_region_ms': after['runtime_ms'] - before['runtime_ms'],
        'vm_reductions_region': after['vm_reductions'] - before['vm_reductions'],
        'vm_gc_count_region': after['garbage_collection'][0] - before['garbage_collection'][0],
        'run_queue_before_after': [before['run_queue'], after['run_queue']],
        'database_state_before_after': [before['database'], after['database']],
        'shared_writer_before_after': [before['writer_shared_cluster'], after['writer_shared_cluster']],
        'table_state_before_after': [before['tables'], after['tables']]})

lookup = {(r['arm'], r['case'], r['concurrency'], r['repeat']): r for r in rows}
pairs = []
for target, baseline in [('b-legacy','a-sql'), ('c-inherited','b-legacy'), ('d-fused','c-inherited'),
                         ('d-fused','b-legacy'), ('d-fused','a-sql'), ('e-query','d-fused'),
                         ('a-query','a-sql'), ('e-query','a-query')]:
    for case in ['hotspot', 'distributed']:
        for c in [4,12,24]:
            observations = []
            for repeat in [1,2,3]:
                t = lookup.get((target,case,c,repeat)); b = lookup.get((baseline,case,c,repeat))
                if t and b:
                    observations.append({'repeat': repeat,
                        'throughput_ratio': t['changes_per_second'] / b['changes_per_second'],
                        'total_p95_ratio': t['request_total']['p95_ms'] / b['request_total']['p95_ms'],
                        'total_p99_ratio': t['request_total']['p99_ms'] / b['request_total']['p99_ms'],
                        'dispatch_p95_ratio': t['dispatch']['p95_ms'] / b['dispatch']['p95_ms']})
            if observations:
                pairs.append({'target':target,'baseline':baseline,'case':case,'concurrency':c,
                    'paired_rounds':len(observations),'all_three_paired':len(observations)==3,
                    'median_paired_throughput_ratio':statistics.median(x['throughput_ratio'] for x in observations),
                        'ratio_summary': {k: {'median':statistics.median(x[k] for x in observations),
                                              'min':min(x[k] for x in observations),
                                              'max':max(x[k] for x in observations)}
                                          for k in ['throughput_ratio','total_p95_ratio','total_p99_ratio','dispatch_p95_ratio']},
                    'observations':observations})

result = {'status':'complete_observed' if complete else 'in_progress_observed_only',
    'generated_at':datetime.datetime.now(datetime.timezone.utc).isoformat(),
    'matrix_complete':complete,'scope_change':state.get('scope_change'),'negative_labels':state['negative'],'completed_windows':len(rows),'required_windows':required,
    'controller_status':state['status'],'active':state.get('active'), 'rows':rows, 'pairs':pairs,
    'limits':['no automatic A1 decision','normal windows omit detailed SQL tracing',
        'queries-mode checkout metric is bookkeeping, not pool wait',
        'VM CPU/GC region includes input, foreground tail and harness; shared writer is cluster-wide',
        'medians of per-window quantiles are not a pooled request quantile']}
(DOC / 'evidence/paired-matrix-current.json').write_text(json.dumps(result,ensure_ascii=False,indent=2)+'\n')
lines=['# 新增同步路径配对数据', '', '> 状态：'+('current' if complete else 'in-progress'), '',
       f'已核验{len(rows)}/{required}窗；控制器状态{state["status"]}。仅完整三轮配对支持最终方向判断。', '',
       '总请求时间含客户端连接构造和入队至完成；dispatch排除该构造和首次checkout。单位ms。', '',
       '| 场景 | 并发 | 轮次 | 组 | 有效变化/s | 总p50 | 总p95 | 总p99 | dispatch p95 | 后台观察 | 10秒预算 |',
       '| --- | --- | --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | --- |']
for r in rows:
    b=r['background']; budget=b['normal_10s_budget_met']
    status = {'drained':'已排空','observation_timeout':'超时未排空','not_applicable':'无后台','error':'其他错误'}[b['status']]
    budget_text = '通过' if budget is True else '失败' if budget is False else '不适用' if b['status']=='not_applicable' else '未知'
    observed = b['observation_ms']
    remaining = (b['final_backlog'] or {}).get('pending_units')
    status += f'（观察 {observed:.2f}ms，剩余 {remaining}）' if observed is not None else ''
    lines.append(f'| {r["case"]} | {r["concurrency"]} | {r["repeat"]} | {r["arm"]} | {r["changes_per_second"]:.3f} | {r["request_total"]["p50_ms"]:.3f} | {r["request_total"]["p95_ms"]:.3f} | {r["request_total"]["p99_ms"]:.3f} | {r["dispatch"]["p95_ms"]:.3f} | {status} | {budget_text} |')
lines += ['', '后台观察从收齐任务、状态采样、原始证据落盘及积压查询之后开始。停写至排空精确时长未知，已观测排空时长及超时观察时长均为下界。超时预算失败；无后台不适用。', '',
          '## 后台详细结果', '', '| 轮次 | 组 | 前台尾部ms | 工具尾部ms | 观察ms | 排空ms（观察起点） | 结束积压 | 剩余积压 | 事件确认 | 作业校验 | 其他错误 |', '| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |']
for r in rows:
    b=r['background']
    if b['status']=='not_applicable':
        continue
    lines.append(f"| {r['repeat']} | {r['arm']} | {b['foreground_tail_ms']:.3f} | {b['harness_tail_ms']:.3f} | {b['observation_ms']} | {b['observed_drain_ms']} | {b['end_backlog']} | {b['final_backlog']} | {b['native_event_acknowledgements']} | {b['jobs_validation']} | {b['other_errors']} |")
lines += ['', '## 同轮比率', '', '| 场景 | 并发 | 对照 | 轮次 | 吞吐比 | 总p95比 | 总p99比 | dispatch p95比 |',
          '| --- | --- | --- | --- | ---: | ---: | ---: | ---: |']
for p in pairs:
    for x in p['observations']:
        lines.append(f'| {p["case"]} | {p["concurrency"]} | {p["target"]}/{p["baseline"]} | {x["repeat"]} | {x["throughput_ratio"]:.3f} | {x["total_p95_ratio"]:.3f} | {x["total_p99_ratio"]:.3f} | {x["dispatch_p95_ratio"]:.3f} |')
lines += ['', '## 三轮配对中位数及范围', '', '| 对照 | 吞吐比 | 总p95比 | 总p99比 |', '| --- | --- | --- | --- |']
for p in pairs:
    def ratio(k):
        v=p['ratio_summary'][k]
        return f"{v['median']:.3f}（{v['min']:.3f}–{v['max']:.3f}）"
    lines.append(f"| {p['target']}/{p['baseline']} | {ratio('throughput_ratio')} | {ratio('total_p95_ratio')} | {ratio('total_p99_ratio')} |")
(DOC / 'comparison-tables.md').write_text('\n'.join(lines)+'\n')
print(json.dumps({'status':result['status'],'completed':len(rows),'active':state.get('active')}))
if args.require_complete and not complete:
    raise SystemExit(f'{required} planned windows are not complete')
