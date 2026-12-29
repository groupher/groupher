#!/usr/bin/env python3
"""矩阵结束后从原始采样重算全部摘要；不访问数据库，不写回原运行目录。"""
import argparse
import datetime
import hashlib
import json
import math
from pathlib import Path
import subprocess
import sys
import tempfile


def load(path):
    return json.loads(path.read_text())


def digest(path):
    value = hashlib.sha256()
    with path.open('rb') as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b''):
            value.update(chunk)
    return value.hexdigest()


def run(command, root):
    result = subprocess.run(command, cwd=root, capture_output=True, text=True)
    if result.returncode:
        raise RuntimeError(f"离线汇总失败: {result.stderr[-2000:]}")


def main():
    root = Path(__file__).resolve().parents[3]
    folder = root / '.playwright/interaction-a0'
    evidence = root / 'docs/feature/interaction/roadmap/async-reaction-stats-a0/evidence'
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output', type=Path, default=evidence / 'matrix-raw-validation.json')
    args = parser.parse_args()
    state = load(folder / 'comparison-matrix-p4/state.json')
    if state['status'] not in ['complete', 'complete_with_negative_results']:
        raise SystemExit('矩阵未结束，暂不执行批量原始重算。')

    verified = []
    with tempfile.TemporaryDirectory(prefix='interaction-a0-raw-verify-') as directory:
        temporary = Path(directory)
        matrix_path = temporary / 'matrix.json'
        run([sys.executable, str(root / 'scripts/experiments/interaction-a0/summarize-matrix.py'),
             '--require-complete', '--output', str(matrix_path)], root)
        matrix = load(matrix_path)
        assert matrix['matrix_complete'] and len(matrix['rows']) == 162
        for record in matrix['rows']:
            original_path = Path(record['raw_summary'])
            original_hash = digest(original_path)
            assert original_hash == record['raw_summary_sha256'], record['label']
            original = load(original_path)
            output = temporary / (record['label'] + '.json')
            command = [sys.executable,
                       str(root / 'scripts/experiments/interaction-a0/summarize-baseline.py'),
                       str(original_path.parent), '--output', str(output)]
            if original['manifest']['exit_code'] != 0:
                command.append('--include-negative')
            run(command, root)
            assert load(output) == original, f"原始采样重算与既有摘要不一致: {record['label']}"
            row = original['rows'][0]
            expected_rate = row['confirmed_changed_in_window'] / (row['window_ms'] / 1000)
            assert math.isclose(row['changes_per_second'], expected_rate,
                                rel_tol=1e-12, abs_tol=1e-9), record['label']
            assert digest(original_path) == original_hash, '核验期间原摘要发生变化'
            report = original_path.parent / 'report.ndjson'
            manifest = original_path.parent / 'manifest.json'
            verified.append({'label': record['label'], 'raw_summary': str(original_path),
                             'raw_summary_sha256': original_hash,
                             'raw_report': str(report), 'raw_report_sha256': digest(report),
                             'manifest': str(manifest), 'manifest_sha256': digest(manifest),
                             'recomputed_semantic_match': True,
                             'throughput_independently_recalculated': True})
        result = {'status': 'all_raw_windows_recomputed_and_matched',
                  'checked_at': datetime.datetime.now(datetime.timezone.utc).isoformat(),
                  'windows': len(verified), 'rows': verified,
                  'source_scripts': {name: digest(root / 'scripts/experiments/interaction-a0' / name)
                                     for name in ['verify-matrix-raw.py', 'summarize-matrix.py',
                                                  'summarize-baseline.py']},
                  'decision_budget_sha256': matrix['decision_budget_sha256'],
                  'scope': ['使用同一已记录口径从原始请求重算各窗分位数，语义比较完整摘要。',
                            '吞吐另由窗口内确认变化数/固定窗口重算；失败后台保持负面。',
                            '只读采样文件，重算结果位于自动清理的临时目录；无数据库动作。',
                            '一致性核验不代表性能预算通过，也不批准A1。']}
    args.output.write_text(json.dumps(result, ensure_ascii=False, indent=2) + '\n')
    print(json.dumps({'status': result['status'], 'windows': len(verified),
                      'output': str(args.output)}, ensure_ascii=False))


if __name__ == '__main__':
    main()
