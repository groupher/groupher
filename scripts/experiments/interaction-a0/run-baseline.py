#!/usr/bin/env python3
"""在已登记隔离 checkout 重复运行真实 GraphQL 基线，保留原始证据。"""
import argparse
import datetime
import hashlib
import json
import os
from pathlib import Path
import subprocess

parser = argparse.ArgumentParser()
parser.add_argument('--case', choices=['hotspot', 'distributed'], required=True)
parser.add_argument('--concurrency', type=int, choices=[4, 12, 24], required=True)
parser.add_argument('--requests', type=int, default=12000)
parser.add_argument('--window-ms', type=int, default=30000)
parser.add_argument('--label', required=True)
args = parser.parse_args()
root = Path(subprocess.check_output(['git', 'rev-parse', '--show-toplevel'], text=True).strip())
allowed = {
    Path('/Users/xieyiming/.codex/worktrees/interaction-async-a0/groupher'): '27025a9753034cdaa73a4b31097c2248b8844998',
    Path('/Users/xieyiming/.codex/worktrees/interaction-a0-g0-sql/groupher'): 'b5735d3480f34c03f8edbb059f00a01a2c96c2e1',
}
sha = subprocess.check_output(['git', 'rev-parse', 'HEAD'], cwd=root, text=True).strip()
if allowed.get(root) != sha or not (root / '.git').is_file():
    raise SystemExit('拒绝未登记的基准 checkout 或 SHA')
if args.window_ms < 30000:
    raise SystemExit('正式窗口至少 30000 ms')
if not args.label.replace('-', '').replace('_', '').isalnum():
    raise SystemExit('label 只能使用字母、数字、横线与下划线')
run = root / '.playwright/interaction-a0' / args.label
run.mkdir(parents=True, exist_ok=False)
test_path = root / 'backend/api/test/performance/posts/vote_load_test.exs'
claim = json.loads((root / 'local/dev-hub/config/database-target.json').read_text())
database = claim['targets']['test']['database']
if not database.endswith('_test') or not database.startswith('groupher_'):
    raise SystemExit('拒绝非隔离 test 库')
settings = subprocess.check_output([
    'psql', '-X', '-h', '127.0.0.1', '-U', 'postgres', '-d', database, '-At', '-c',
    "SELECT name,setting,unit FROM pg_settings WHERE name IN ('shared_buffers','max_connections','synchronous_commit','wal_level','checkpoint_timeout','max_wal_size','fsync','full_page_writes','work_mem') ORDER BY name"
], text=True)
(run / 'postgres-settings.txt').write_text(settings)
env = os.environ.copy()
env.update({
    'MIX_ENV': 'test', 'TEST_REF_ISOLATED': '1', 'INTERACTION_LOAD_FORMAL': '1',
    'INTERACTION_LOAD_CASES': args.case, 'INTERACTION_LOAD_MODE': 'sustained',
    'INTERACTION_LOAD_CONCURRENCY': str(args.concurrency), 'INTERACTION_LOAD_REQUESTS': str(args.requests),
    'INTERACTION_LOAD_WINDOW_MS': str(args.window_ms), 'INTERACTION_LOAD_WARMUP_REQUESTS': '64',
    'INTERACTION_LOAD_DISTRIBUTED_TARGETS': '64', 'INTERACTION_LOAD_TEST_TIMEOUT_MS': '1800000',
    'SCENARIO_GRAPHQL_DIR': str(root / '.playwright/interaction-a0/graphql'),
    'INTERACTION_LOAD_REPORT': str(run / 'report.ndjson'),
})
manifest = {'started_at': datetime.datetime.now(datetime.timezone.utc).isoformat(), 'sha': sha,
            'root': str(root), 'database': database, 'args': vars(args), 'background': 'paused: test application excludes Oban and Dispatcher',
            'test_sha256': hashlib.sha256(test_path.read_bytes()).hexdigest(),
            'environment': {k: env[k] for k in env if k.startswith(('INTERACTION_LOAD_', 'SCENARIO_GRAPHQL_'))}}
(run / 'manifest.json').write_text(json.dumps(manifest, indent=2) + '\n')
print(str(run), flush=True)
with (run / 'runner.log').open('w') as log:
    result = subprocess.run(['mix', 'test', str(test_path), '--include', 'performance'], cwd=root / 'backend/api', env=env, stdout=log, stderr=subprocess.STDOUT)
manifest.update({'finished_at': datetime.datetime.now(datetime.timezone.utc).isoformat(), 'exit_code': result.returncode})
(run / 'manifest.json').write_text(json.dumps(manifest, indent=2) + '\n')
raise SystemExit(result.returncode)
