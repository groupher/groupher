#!/usr/bin/env python3
"""只读汇总 P3 热点及 P4 分散/普通读；未结束时不判完整矩阵通过。"""
import argparse
import hashlib
import json
import math
from pathlib import Path
import statistics


def load(path):
    return json.loads(path.read_text())


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def percentiles(values):
    if not values:
        return None
    values = sorted(values)
    return {f'p{p}_ms': values[max(0, math.ceil(len(values) * p / 100) - 1)] / 1000
            for p in [50, 95, 99]}


def render_tables(result):
    lines = ['# 六组矩阵汇总表', '',
             f"状态：{'全部预定窗口已记录' if result['matrix_complete'] else '进行中'}；{result['completed_windows']}/162。窗口记录完成与预算通过分别判断。", '',
             '下列数字为各窗指标的三轮中位数，不是合并请求总体分位数。请求延迟包括已发起并在停写后完成的请求；吞吐只计30秒窗口内确认的实际变化。checkout为请求连接获取阶段，不是完整连接占用。', '',
             '完整原始摘要路径、哈希及逐对比率见 `evidence/comparison-matrix-current.json`。正式吞吐窗关闭详细成本采集，SQL/CPU/修改行/清理与存储见独立千次成本报告；缺失项不能填零。', '']
    names = {'hotspot': '单篇热点', 'distributed': '64篇分散', 'hot_read': '热点写入叠加普通读取'}
    for cell in result['cells']:
        lines += [f"## {names[cell['case']]}，并发{cell['concurrency']}", '']
        if not cell['complete_three_paired_rounds']:
            lines += [f"已记录{cell['windows']}/18，尚未完成三轮六组，不输出完整单元排名。", '']
            continue
        lines += ['| 组 | 有效变化/s | 请求p50 ms | p95 ms | p99 ms | checkout p95 ms | 自动结清≤10s轮数 |',
                  '| --- | ---: | ---: | ---: | ---: | ---: | --- |']
        for group, metrics in cell['groups'].items():
            drain = ('不适用' if group == 'g1' else '仅受控消费' if group == 'g2'
                     else f"{metrics['normal_auto_drain_within_10s_rounds']}/3")
            lines.append(f"| {group} | {metrics['median_changes_per_second']:.3f} | {metrics['median_request_p50_ms']:.3f} | {metrics['median_request_p95_ms']:.3f} | {metrics['median_request_p99_ms']:.3f} | {metrics['median_checkout_p95_ms']:.3f} | {drain} |")
        lines += ['', '自动结清轮数按冻结10秒预算计算，未结清的观察时间不当作排空时间。G3最后检查已无积压时，其检查耗时不能作为逐事件可见性延迟。', '']
        if cell['case'] == 'hot_read':
            lines += ['| 组 | 三窗实际普通读数 | 普通读p50 ms | p95 ms | p99 ms | checkout p95 ms |',
                      '| --- | ---: | ---: | ---: | ---: | ---: |']
            for group, metrics in cell['groups'].items():
                lines.append(f"| {group} | {metrics['ordinary_read_count']} | {metrics['median_ordinary_read_p50_ms']:.3f} | {metrics['median_ordinary_read_p95_ms']:.3f} | {metrics['median_ordinary_read_p99_ms']:.3f} | {metrics['median_ordinary_read_checkout_p95_ms']:.3f} |")
            lines += ['']
        lines += ['| G4对照 | 三轮吞吐比 | 三轮请求p95比 | 三轮请求p99比 |',
                  '| --- | --- | --- | --- |']
        for baseline, pairs in cell['g4_paired_ratios'].items():
            columns = [' / '.join(f"{pair[key]:.3f}" for pair in pairs)
                       for key in ['throughput_ratio', 'request_p95_ratio', 'request_p99_ratio']]
            lines.append('| ' + baseline + ' | ' + ' | '.join(columns) + ' |')
        lines += ['']
        if cell['case'] == 'hot_read':
            lines += ['| G4普通读对照 | 三轮读p95比 | 三轮读p99比 |',
                      '| --- | --- | --- |']
            for baseline, pairs in cell['g4_paired_ratios'].items():
                columns = [' / '.join(f"{pair[key]:.3f}" for pair in pairs)
                           for key in ['ordinary_read_p95_ratio', 'ordinary_read_p99_ratio']]
                lines.append('| ' + baseline + ' | ' + ' | '.join(columns) + ' |')
            lines += ['']
    lines += ['G1只代表前台理论边界，G2只在停写后受控消费，G4尚未包含全部正式消费者。共享主机环境、P3/P4准备策略和独立故障/成本限制见01、04与05报告；该表不能单独批准A1。', '']
    return '\n'.join(lines)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--require-complete', action='store_true')
    parser.add_argument('--output', type=Path)
    parser.add_argument('--markdown-output', type=Path)
    args = parser.parse_args()
    root = Path(__file__).resolve().parents[3]
    evidence = root / 'docs/feature/interaction/roadmap/async-reaction-stats-a0/evidence'
    expected_budget_sha = 'efdb29345b56cb80872ea8437e8e1df5c13e97da79e47d52ee4d66000e88f1c7'
    assert digest(evidence / 'decision-budget-v1.json') == expected_budget_sha
    assert (evidence / 'decision-budget-v1.sha256').read_text().split()[0] == expected_budget_sha
    controls = {'g0-dev': root.parents[1] / 'interaction-a0-g0-dev-control/groupher',
                'g0-sql': root.parents[1] / 'interaction-a0-g0-cost/groupher'}
    groups = ['g0-dev', 'g0-sql', 'g1', 'g2', 'g3', 'g4']
    rows, states, seen, common_documents = [], {}, set(), None
    for profile, modes in [('p3', ['hotspot']), ('p4', ['distributed', 'hot_read'])]:
        folder = root / f'.playwright/interaction-a0/comparison-matrix-{profile}'
        state = load(folder / 'state.json')
        expected_sources = load(folder / 'sources.json')
        states[profile] = {'status': state['status'], 'active': state.get('active'),
                           'updated_at': state.get('updated_at'),
                           'source_manifest': str(folder / 'sources.json'),
                           'source_manifest_sha256': digest(folder / 'sources.json')}
        for label in state['completed']:
            matches = [(group, mode, concurrency, repeat)
                       for group in groups for mode in modes
                       for concurrency in [4, 12, 24] for repeat in [1, 2, 3]
                       if label == f'{profile}-{group}-{mode}-c{concurrency}-r{repeat}']
            if not matches:
                # P3 的失败准备尝试没有有效正式窗口，不从文件名猜测有效性。
                raise ValueError(f'控制器包含非预定有效窗口: {label}')
            group, mode, concurrency, repeat = matches[0]
            key = (group, mode, concurrency, repeat)
            assert key not in seen, key
            seen.add(key)
            path = controls.get(group, root) / f'.playwright/interaction-a0/{label}/summary.json'
            summary = load(path)
            manifest = summary['manifest']
            expected_sha = ('b5735d3480f34c03f8edbb059f00a01a2c96c2e1' if group == 'g0-sql'
                            else '27025a9753034cdaa73a4b31097c2248b8844998')
            assert manifest['sha'] == expected_sha, label
            assert manifest['root'] == str(controls.get(group, root)), label
            assert manifest['database'].endswith('_test') and manifest['per_window_empty_database'], label
            assert manifest['pool_sizes'] == {'foreground': 20, 'background': 2, 'oban_notifier_connections': 1}, label
            assert manifest['experiment_sources'] == {p: sha for p, sha in expected_sources.items()
                                                       if p != 'scripts/experiments/interaction-a0/run-comparison.py'}, label
            if common_documents is None:
                common_documents = manifest['request_documents']
                assert set(common_documents) == {'UpvotePost.graphql', 'UndoUpvotePost.graphql'}, label
            assert manifest['request_documents'] == common_documents, label
            assert manifest['args']['cost'] is False and manifest['args']['fixture'] == 'prior_state', label
            assert len(summary['rows']) == 1, label
            row = summary['rows'][0]
            assert row['foreground_validation']['status'] == 'passed', label
            assert manifest['measurement_status'] == 'foreground_recorded', label
            assert manifest['exit_code'] in [0, 2], label
            if manifest['exit_code'] == 2:
                assert manifest.get('acceptance_status') == 'negative_background_result', label
                assert (any((row.get(key) or {}).get('status') == 'failed'
                            for key in ['background_validation', 'jobs_validation']) or
                        (row.get('domain_failure_count_delta') or 0) > 0), label
            assert row['window_ms'] >= 30000 and row['concurrency'] == concurrency, label
            assert row['mode'] == mode and row['experiment_group'] == group, label
            assert row['requested_count'] == 16000 and row['warmup_requests'] == 64, label
            assert not row['pool_exhausted_before_deadline'], label
            assert row['unresolved_count'] == row['client_timeout_count'] == row['client_exit_count'] == row['failed_count'] == 0, label
            assert row['runtime_profile'] == 'p3-ordinary-pools-consumer-progress', label
            if profile == 'p4':
                assert row['load_profile'] == 'p4-serial-distributed-preparation', label
            probes = row['ordinary_read_probes']
            assert mode != 'hot_read' or probes and all(p['correct'] for p in probes), label
            latency = row['latency_all_sent_including_drain']
            rows.append({'label': label, 'group': group, 'case': mode,
                         'concurrency': concurrency, 'repeat': repeat,
                         'changes_per_second': row['changes_per_second'],
                         'changed_in_window': row['confirmed_changed_in_window'],
                         'latency_all_sent_including_drain': latency,
                         'ordinary_read_count': len(probes),
                         'ordinary_read_latency': percentiles([p['total_us'] for p in probes]),
                         'ordinary_read_checkout': percentiles([p['checkout_us'] for p in probes]),
                         'background_drain_us': row.get('background_drain_us'),
                         'background_observed_us': row.get('background_observed_us'),
                         'background_validation': row.get('background_validation'),
                         'jobs_validation': row.get('jobs_validation'),
                         'domain_failure_count_delta': row.get('domain_failure_count_delta'),
                         'native_event_acknowledgements': row.get('native_event_acknowledgements'),
                         'stats_validation_status': (row.get('stats_validation') or {}).get('status'),
                         'raw_summary': str(path), 'raw_summary_sha256': digest(path)})
    cells = []
    for mode in ['hotspot', 'distributed', 'hot_read']:
        for concurrency in [4, 12, 24]:
            cell_rows = [r for r in rows if r['case'] == mode and r['concurrency'] == concurrency]
            complete = len(cell_rows) == 18
            cell = {'case': mode, 'concurrency': concurrency, 'windows': len(cell_rows),
                    'complete_three_paired_rounds': complete}
            if complete:
                cell['groups'] = {}
                for group in groups:
                    selected = [r for r in cell_rows if r['group'] == group]
                    cell['groups'][group] = {
                        'median_changes_per_second': statistics.median(r['changes_per_second'] for r in selected),
                        'median_request_p50_ms': statistics.median(r['latency_all_sent_including_drain']['total_us']['p50_ms'] for r in selected),
                        'median_request_p95_ms': statistics.median(r['latency_all_sent_including_drain']['total_us']['p95_ms'] for r in selected),
                        'median_request_p99_ms': statistics.median(r['latency_all_sent_including_drain']['total_us']['p99_ms'] for r in selected),
                        'median_checkout_p95_ms': statistics.median(r['latency_all_sent_including_drain']['checkout_us']['p95_ms'] for r in selected),
                        'background_passed_rounds': sum((r['background_validation'] or {}).get('status') == 'passed' for r in selected),
                        'background_failed_rounds': sum((r['background_validation'] or {}).get('status') == 'failed' for r in selected),
                        'normal_auto_drain_within_10s_rounds': sum(r['background_drain_us'] is not None and r['background_drain_us'] <= 10000000 for r in selected) if group not in ['g1', 'g2'] else None,
                        'ordinary_read_count': sum(r['ordinary_read_count'] for r in selected),
                        'median_ordinary_read_p50_ms': statistics.median(r['ordinary_read_latency']['p50_ms'] for r in selected) if mode == 'hot_read' else None,
                        'median_ordinary_read_p95_ms': statistics.median(r['ordinary_read_latency']['p95_ms'] for r in selected) if mode == 'hot_read' else None,
                        'median_ordinary_read_p99_ms': statistics.median(r['ordinary_read_latency']['p99_ms'] for r in selected) if mode == 'hot_read' else None,
                        'median_ordinary_read_checkout_p95_ms': statistics.median(r['ordinary_read_checkout']['p95_ms'] for r in selected) if mode == 'hot_read' else None}
                pairs = {}
                for baseline in ['g0-dev', 'g0-sql']:
                    pairs[baseline] = []
                    for repeat in [1, 2, 3]:
                        candidate = next(r for r in cell_rows if r['group'] == 'g4' and r['repeat'] == repeat)
                        control = next(r for r in cell_rows if r['group'] == baseline and r['repeat'] == repeat)
                        pairs[baseline].append({
                            'repeat': repeat,
                            'throughput_ratio': candidate['changes_per_second'] / control['changes_per_second'],
                            'request_p95_ratio': candidate['latency_all_sent_including_drain']['total_us']['p95_ms'] / control['latency_all_sent_including_drain']['total_us']['p95_ms'],
                            'request_p99_ratio': candidate['latency_all_sent_including_drain']['total_us']['p99_ms'] / control['latency_all_sent_including_drain']['total_us']['p99_ms'],
                            'ordinary_read_p95_ratio': candidate['ordinary_read_latency']['p95_ms'] / control['ordinary_read_latency']['p95_ms'] if mode == 'hot_read' else None,
                            'ordinary_read_p99_ratio': candidate['ordinary_read_latency']['p99_ms'] / control['ordinary_read_latency']['p99_ms'] if mode == 'hot_read' else None})
                cell['g4_paired_ratios'] = pairs
            cells.append(cell)
    complete = len(rows) == 162 and all(c['complete_three_paired_rounds'] for c in cells)
    result = {'status': 'complete_matrix_observed' if complete else 'in_progress',
              'matrix_complete': complete, 'completed_windows': len(rows), 'required_windows': 162,
              'states': states, 'cells': cells, 'rows': rows,
              'common_request_documents': common_documents,
              'manifest_comparability': 'all recorded windows checked: exact baseline/root, isolated test DB, empty reset, 20/2 pools, same profile sources, request hashes and prior_state without detailed cost sampling',
              'decision_budget_sha256': expected_budget_sha,
              'frozen_decision_budget_verified': True,
              'limitations': ['有效前台窗口与后台预算通过分开；失败后台保留，不以零值替代未排空。',
                             'background_passed_rounds仅表示测试的60秒后台确认断言，不表示预算10秒自动追平通过；G1/G2不适用自动追平合同。',
                             'P3热点与P4分散/普通读分别使用该场景共同加载版本，不跨场景混作配对。',
                             '分位数按各窗口请求/探针计算，三轮中位数不是合并请求总体分位数。',
                             'G1无可靠事件，不定义后台追平；G2仅停写后受控消费；G4并非全业务最终性能。',
                             '完整矩阵观测结束不等于性能预算通过或批准A1；成本/故障/持续负载另见独立实验。']}
    output = args.output or evidence / 'comparison-matrix-current.json'
    output.write_text(json.dumps(result, ensure_ascii=False, indent=2) + '\n')
    if args.markdown_output:
        args.markdown_output.write_text(render_tables(result))
    print(json.dumps({'output': str(output), 'completed': len(rows), 'required': 162,
                      'complete': complete, 'active': states['p4']['active']}, ensure_ascii=False))
    if args.require_complete and not complete:
        raise SystemExit('矩阵未完成，不能作为最终完成证明。')


if __name__ == '__main__':
    main()
