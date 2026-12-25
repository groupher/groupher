#!/usr/bin/env python3
"""当前A0完整矩阵结束后的只读复现前置检查；不暂停进程、不访问数据库。"""
import hashlib
import json
import os
from pathlib import Path
import subprocess


def require(condition, message):
    if not condition:
        raise SystemExit(message)


root = Path(__file__).resolve().parents[3]
folder = root / '.playwright/interaction-a0'
ancestors = set()
cursor = os.getpid()
while cursor and cursor not in ancestors:
    ancestors.add(cursor)
    parent = subprocess.check_output(['ps', '-o', 'ppid=', '-p', str(cursor)], text=True).strip()
    require(parent.isdigit(), '无法核对检查命令的父进程；拒绝复现。')
    cursor = int(parent)
# pgrep不打印命令行，避免输出无关进程参数；方括号避免匹配检查命令自身。
patterns = [r'[r]un-comparison', r'[r]un-baseline',
            r'[r]un-(full-cost|sustainable|outage|fairness|analysis|progress-cost)',
            r'[m]ix test.*test/performance/interaction_a0/']
for pattern in patterns:
    result = subprocess.run(['pgrep', '-f', pattern], capture_output=True, text=True)
    require(result.returncode in [0, 1], '无法确认A0实验进程已退出；拒绝启动复现。')
    matches = {int(pid) for pid in result.stdout.split()}
    # 文档代码块可能整体作为shell -c参数；排除仅含后续命令文本的本命令祖先。
    require(not matches - ancestors, '存在A0实验进程；拒绝启动复现。')

groups = ['g0-dev', 'g0-sql', 'g1', 'g2', 'g3', 'g4']
for profile, cases in [('p3', ['hotspot']), ('p4', ['distributed', 'hot_read'])]:
    state = json.loads((folder / f'comparison-matrix-{profile}/state.json').read_text())
    expected = {f'{profile}-{group}-{case}-c{concurrency}-r{repeat}'
                for group in groups for case in cases
                for concurrency in [4, 12, 24] for repeat in [1, 2, 3]}
    require(len(state['completed']) == len(expected) and set(state['completed']) == expected,
            f'{profile}预定窗口尚未齐全；拒绝重置数据库。')
    if profile == 'p4':
        require(state['status'] in ['complete', 'complete_with_negative_results'],
                'P4尚未终止；拒绝重置数据库。')
require(not (folder / 'baseline-matrix/pause.flag').exists(),
        '仍存在边界预约；拒绝复现。')

sources = json.loads((folder / 'comparison-matrix-p4/sources.json').read_text())
documents = {
    'UpvotePost.graphql': '45f5837d3dce9f54db1af8762b90a7f3dc365fe833250ce7c711db0cc2b89b74',
    'UndoUpvotePost.graphql': 'e39482a6eceecef9be12273c743f9296f75a45646ee0865bc7eb05820333e0c0',
}
for checkout, expected_sha, expected_database in [
    (root, '27025a9753034cdaa73a4b31097c2248b8844998',
     'groupher_groupher_d6af7f10_d6af7f107ce11860_test'),
    (root.parents[1] / 'interaction-a0-g0-dev-control/groupher',
     '27025a9753034cdaa73a4b31097c2248b8844998',
     'groupher_groupher_01e98d91_01e98d91ce362608_test'),
    (root.parents[1] / 'interaction-a0-g0-cost/groupher',
     'b5735d3480f34c03f8edbb059f00a01a2c96c2e1',
     'groupher_groupher_5a6fd8e4_5a6fd8e49b266d17_test'),
]:
    sha = subprocess.check_output(['git', 'rev-parse', 'HEAD'], cwd=checkout, text=True).strip()
    require((checkout / '.git').is_file() and sha == expected_sha, 'checkout或基准SHA变化。')
    claim = json.loads((checkout / 'local/dev-hub/config/database-target.json').read_text())
    require(claim['targets']['test']['database'] == expected_database, '独立测试库归属变化。')
    require(all(hashlib.sha256((checkout / path).read_bytes()).hexdigest() == digest
                for path, digest in sources.items()), '当前P4源码变化；需另登记复现版本。')
    require(all(hashlib.sha256((checkout / '.playwright/interaction-a0/graphql' / name).read_bytes()).hexdigest() == digest
                for name, digest in documents.items()), '请求选集变化；需另登记复现版本。')

budget = root / 'docs/feature/interaction/roadmap/async-reaction-stats-a0/evidence/decision-budget-v1.json'
require(hashlib.sha256(budget.read_bytes()).hexdigest() ==
        'efdb29345b56cb80872ea8437e8e1df5c13e97da79e47d52ee4d66000e88f1c7',
        '冻结预算变化。')
print(json.dumps({'status': 'safe_to_start_one_replay', 'database_actions': 0,
                  'scope': '仅核对独占复现前置条件，不代表性能预算通过；仍须使用全新标签。'},
                 ensure_ascii=False))
