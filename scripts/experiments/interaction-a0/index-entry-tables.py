#!/usr/bin/env python3
"""从编译模型取得物理表，补全文字候选；不启动应用或连接数据库。"""
import json
import os
from pathlib import Path
import re
import subprocess

root = Path(__file__).resolve().parents[3]
evidence = root / 'docs/feature/interaction/roadmap/async-reaction-stats-a0/evidence'
metadata_path = evidence / 'physical-model-types.json'
subprocess.run(['elixir', '-pa', '_build/test/lib/*/ebin',
                '../../scripts/experiments/interaction-a0/model-metadata.exs'],
               cwd=root / 'backend/api', env=os.environ | {'A0_MODEL_METADATA': str(metadata_path)}, check=True)
metadata = json.loads(metadata_path.read_text())
tables = sorted(row['table'] for row in metadata['rows'] if any(row['module'].endswith(suffix) for suffix in
                ['ReactionInfo', 'EmotionInfo', 'ArticleUpvote', 'CommentUpvote',
                 'ArticleUserEmotion', 'CommentUserEmotion', 'ArticleCollect']))
assert len(tables) == 15 and len(set(tables)) == 15


def references(pattern, paths, globs):
    command = ['rg', '--json', '-n', pattern, *paths]
    for glob in globs:
        command.extend(['--glob', glob])
    process = subprocess.run(command, cwd=root, capture_output=True, text=True)
    if process.returncode not in [0, 1]:
        raise RuntimeError(process.stderr)
    rows = []
    for line in process.stdout.splitlines():
        event = json.loads(line)
        if event['type'] == 'match':
            value = event['data']
            rows.append({'path': value['path']['text'], 'line': value['line_number'],
                         'text': value['lines']['text'].strip()})
    return rows


pattern = '|'.join(re.escape(table) for table in tables)
rows = references(pattern, ['backend/api/lib', 'backend/api/priv/repo/migrations', 'backend/api/sdk', 'scripts'],
                  ['!scripts/experiments/**'])
(evidence / 'entry-physical-table-references-v2.json').write_text(json.dumps({
    'scope': 'expanded from actual compiled concrete model sources; literal candidates, not call-graph proof; experiment scripts excluded',
    'tables': tables, 'pattern': pattern, 'rows': rows}, ensure_ascii=False, indent=2) + '\n')
pattern = 'upvotesCount|collectsCount|emotionCounts|viewerHasUpvoted|viewerHasCollected|viewerHasReacted|users_count|latest_users|upvoted_user_ids|collected_user_ids|defmodule'
rows = references(pattern, ['backend/api/sdk', 'backend/api/lib/groupher_server/cms/model/interaction'], ['*.gql', '*.ex'])
(evidence / 'entry-query-shared-references.json').write_text(json.dumps({
    'scope': 'SDK .gql与生成投影的共享宏/Bitmap类型补充；不是新增业务写入口',
    'pattern': pattern, 'rows': rows}, ensure_ascii=False, indent=2) + '\n')
subprocess.run(['python3', str(root / 'scripts/experiments/interaction-a0/classify-entry-candidates.py')], cwd=root, check=True)
