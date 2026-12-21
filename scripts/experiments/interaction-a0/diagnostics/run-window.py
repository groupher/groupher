#!/usr/bin/env python3
"""在已登记隔离 checkout 运行六组共用 GraphQL 执行器的隔离实验，保留原始证据。"""
import argparse
import datetime
import hashlib
import json
import os
from pathlib import Path
import subprocess

parser = argparse.ArgumentParser()
parser.add_argument('--group', choices=['g0-dev', 'g0-sql', 'g1', 'g2', 'g3', 'g4'], required=True)
parser.add_argument('--case', choices=['hotspot', 'distributed', 'hot_read'], required=True)
parser.add_argument('--concurrency', type=int, choices=[4, 12, 24], required=True)
parser.add_argument('--requests', type=int, default=12000)
parser.add_argument('--window-ms', type=int, default=30000)
parser.add_argument('--label', required=True)
parser.add_argument('--cost', action='store_true')
parser.add_argument('--pilot', action='store_true')
parser.add_argument('--profile', choices=['v1','v2'], default='v2')
parser.add_argument('--verify-bulk', action='store_true')
parser.add_argument('--checkout', choices=['window','queries'], default='window')
parser.add_argument('--reuse-pilot-db', action='store_true')
parser.add_argument('--variant', choices=['original','identity','stats','combined','fact_fused'], default='original')
parser.add_argument('--fixture', choices=['command_warm', 'prior_state'], default='prior_state')
args = parser.parse_args()
root = Path(subprocess.check_output(['git', 'rev-parse', '--show-toplevel'], text=True).strip())
allowed = {
    Path('/Users/xieyiming/.codex/worktrees/interaction-async-a0/groupher'): '27025a9753034cdaa73a4b31097c2248b8844998',
    Path('/Users/xieyiming/.codex/worktrees/interaction-a0-g0-cost/groupher'): 'b5735d3480f34c03f8edbb059f00a01a2c96c2e1',
    Path('/Users/xieyiming/.codex/worktrees/interaction-a0-g0-dev-control/groupher'): '27025a9753034cdaa73a4b31097c2248b8844998',
}
sha = subprocess.check_output(['git', 'rev-parse', 'HEAD'], cwd=root, text=True).strip()
if allowed.get(root) != sha or not (root / '.git').is_file():
    raise SystemExit('拒绝未登记的基准 checkout 或 SHA')
if not args.pilot and args.window_ms < 30000:
    raise SystemExit('正式窗口至少 30000 ms')
if not args.label.replace('-', '').replace('_', '').isalnum():
    raise SystemExit('label 只能使用字母、数字、横线与下划线')
run = root / '.playwright/interaction-a0/diagnostics' / args.label
main = Path('/Users/xieyiming/.codex/worktrees/interaction-async-a0/groupher')
expected_root = {'g0-sql': Path('/Users/xieyiming/.codex/worktrees/interaction-a0-g0-cost/groupher'), 'g0-dev': Path('/Users/xieyiming/.codex/worktrees/interaction-a0-g0-dev-control/groupher')}.get(args.group, main)
if root != expected_root:
    raise SystemExit('实验组与 checkout 不匹配')
controller = main / '.playwright/interaction-a0/baseline-matrix/state.json'
if controller.exists():
    status = json.loads(controller.read_text())['status']
    if status not in ['waiting_at_boundary', 'complete', 'superseded_at_boundary']:
        raise SystemExit('历史矩阵尚未在窗口边界暂停，拒绝并行采样')
auxiliary = main / '.playwright/interaction-a0/after-probe-state.json'
if auxiliary.exists() and json.loads(auxiliary.read_text())['status'] == 'running':
    raise SystemExit('成本或 Analysis 实验正在执行，拒绝并行采样')
test_path = root / ('backend/api/test/performance/interaction_a0/diagnostics/'+('bulk_comparison_load_test.exs' if args.profile == 'v2' else 'comparison_load_test.exs'))
assert args.label.startswith('d12-')
run.mkdir(parents=True, exist_ok=False)
if root != main:
    paths = ['scripts/experiments/interaction-a0/diagnostics/'+name for name in ['paths.exs','boundary.exs','article-stats-sql.exs','projection-sql.exs','state.exs','bulk-readback.exs']] + [str(test_path.relative_to(root))]
    for f in paths:
        dest=root/f; dest.parent.mkdir(parents=True, exist_ok=True)
        if dest.exists() and dest.read_bytes() != (main/f).read_bytes():
            old=hashlib.sha256(dest.read_bytes()).hexdigest()
            known=any(json.loads(m.read_text()).get('sources', json.loads(m.read_text()).get('experiment_sources',{})).get(f)==old for parent in [main, root] for m in (parent/'.playwright/interaction-a0/diagnostics').glob('*/manifest.json'))
            if not known: raise SystemExit('refuse replacing unknown diagnostic source '+f)
        dest.write_bytes((main/f).read_bytes())
claim = json.loads((root / 'local/dev-hub/config/database-target.json').read_text())
database = claim['targets']['test']['database']
if not database.endswith('_test') or not database.startswith('groupher_'):
    raise SystemExit('拒绝非隔离 test 库')
preparation = {'started_at': datetime.datetime.now(datetime.timezone.utc).isoformat(),
               'sha': sha, 'root': str(root), 'database': database, 'args': vars(args),
               'status': 'preparing_empty_managed_test_database'}
(run / 'manifest.json').write_text(json.dumps(preparation, indent=2) + '\n')
if args.reuse_pilot_db:
    assert args.pilot and args.verify_bulk, 'database reuse is restricted to bulk-equivalence pilots'
    (run / 'database-reset.log').write_text('Explicit reuse of this checkout managed isolated test database; unique owned fixtures; not formal throughput.\n')
    preparation['pilot_reused_existing_owned_database'] = True
else:
    with (run / 'database-reset.log').open('w') as log:
        for action in ['drop', 'create', 'migrate']:
            result = subprocess.run(['pnpm', 'devhub', 'db', action, '--target', 'test'],
                                    cwd=root, stdout=log, stderr=subprocess.STDOUT)
            if result.returncode:
                preparation.update({'finished_at': datetime.datetime.now(datetime.timezone.utc).isoformat(),
                                    'exit_code': result.returncode, 'invalid_reason': f'managed test database {action} failed'})
                (run / 'manifest.json').write_text(json.dumps(preparation, indent=2) + '\n')
                raise SystemExit(result.returncode)

settings = subprocess.check_output([
    'psql', '-X', '-h', '127.0.0.1', '-p', '5432', '-U', 'postgres', '-d', database, '-At', '-c',
    "SELECT name,setting,unit FROM pg_settings WHERE name IN ('shared_buffers','max_connections','synchronous_commit','wal_level','checkpoint_timeout','max_wal_size','fsync','full_page_writes','work_mem') ORDER BY name"
], text=True)
(run / 'postgres-settings.txt').write_text(settings)
env = os.environ.copy()
env.update({
    'MIX_ENV': 'test', 'TEST_REF_ISOLATED': '1', 'INTERACTION_LOAD_FORMAL': '0' if args.pilot else '1', 'D12_VARIANT': args.variant, 'D12_OUTER_CHECKOUT': '1' if args.checkout == 'window' else '0', 'D12_VERIFY_BULK': '1' if args.verify_bulk else '0', 'A0_GROUP': args.group, 'A0_COST': '1' if args.cost else '0', 'A0_FIXTURE': args.fixture, 'INTERACTION_LOAD_DIAGNOSTIC': '0',
    'INTERACTION_LOAD_CASES': args.case, 'INTERACTION_LOAD_MODE': 'sustained',
    'INTERACTION_LOAD_CONCURRENCY': str(args.concurrency), 'INTERACTION_LOAD_REQUESTS': str(args.requests),
    'INTERACTION_LOAD_WINDOW_MS': str(args.window_ms), 'INTERACTION_LOAD_WARMUP_REQUESTS': '8' if args.pilot else '64',
    'INTERACTION_LOAD_DISTRIBUTED_TARGETS': '64', 'INTERACTION_LOAD_TEST_TIMEOUT_MS': '1800000',
    'SCENARIO_GRAPHQL_DIR': str(root / '.playwright/interaction-a0/graphql'),
    'INTERACTION_LOAD_REPORT': str(run / 'report.ndjson'),
})
manifest = {'started_at': datetime.datetime.now(datetime.timezone.utc).isoformat(), 'sha': sha,
            'per_window_empty_database': not args.reuse_pilot_db, 'database_reset_log': 'database-reset.log',
            'root': str(root), 'database': database, 'args': vars(args), 'background': {'g0-dev': 'original Dispatcher Interaction Preview continuously active', 'g0-sql': 'original Dispatcher Interaction Preview continuously active',
                           'g1': 'no reliable event and no drain', 'g2': 'event-only frontend then controlled post-window Stats drain',
                           'g3': 'continuous minimal Stats', 'g4': 'continuous isolated Dispatcher Stats Preview'}[args.group],
            'd12_scope': 'pilot' if args.pilot else 'new_paired_diagnostic_comparison_not_old_A0_acceptance', 'd12_variant': args.variant,
            'test_sha256': hashlib.sha256(test_path.read_bytes()).hexdigest(),
            'runtime_profile': 'p3-ordinary-pools-consumer-progress',
            'load_profile': 'd12-v2-bulk-readback-same-input-fixture' if args.profile == 'v2' else 'p4-serial-distributed-preparation',
            'job_schema': 'public' if args.group in ['g0-dev', 'g0-sql'] else 'a0_boundary_jobs',
            'pool_sizes': {'foreground': 20, 'background': 2, 'oban_notifier_connections': 1},
            'environment': {k: env[k] for k in env if k.startswith(('INTERACTION_LOAD_', 'SCENARIO_GRAPHQL_', 'A0_GROUP', 'A0_COST', 'A0_FIXTURE', 'D12_'))}}
sources = ['scripts/experiments/interaction-a0/runtime.exs', 'scripts/experiments/interaction-a0/cost.exs', 'scripts/experiments/interaction-a0/boundary.exs', 'scripts/experiments/interaction-a0/boundary-background.exs',
    'scripts/experiments/interaction-a0/boundary-failures.exs',
           'scripts/experiments/interaction-a0/prior-state.exs', str(test_path.relative_to(root))]
sources += ['scripts/experiments/interaction-a0/diagnostics/'+name for name in ['paths.exs','boundary.exs','article-stats-sql.exs','projection-sql.exs','state.exs']]
if args.profile == 'v2': sources.append('scripts/experiments/interaction-a0/diagnostics/bulk-readback.exs')
manifest['d12_readback_profile'] = args.profile
manifest['d12_checkout_scope'] = args.checkout
manifest['experiment_sources'] = {f: hashlib.sha256((root / f).read_bytes()).hexdigest() for f in sources}
manifest['request_documents'] = {}
for name in ['UpvotePost.graphql', 'UndoUpvotePost.graphql']:
    content = (root / '.playwright/interaction-a0/graphql' / name).read_bytes()
    manifest['request_documents'][name] = hashlib.sha256(content).hexdigest()
    (run / name).write_bytes(content)
for f in sources:
    (run / (manifest['experiment_sources'][f] + '-' + Path(f).name)).write_bytes((root / f).read_bytes())
(run / 'manifest.json').write_text(json.dumps(manifest, indent=2) + '\n')
print(str(run), flush=True)
with (run / 'runner.log').open('w') as log:
    result = subprocess.run(['mix', 'test', str(test_path), '--include', 'performance'], cwd=root / 'backend/api', env=env, stdout=log, stderr=subprocess.STDOUT)
manifest.update({'finished_at': datetime.datetime.now(datetime.timezone.utc).isoformat(), 'exit_code': result.returncode})
if result.returncode == 0 and any(word in (run / 'runner.log').read_text() for word in ['[error]', 'too_many_connections', 'failed to connect']):
    manifest['exit_code'] = 2
    manifest['invalid_reason'] = 'runner has background or database errors despite green ExUnit'
report_path = run / 'report.ndjson'
if report_path.exists():
    rows = [json.loads(line) for line in report_path.read_text().splitlines() if line.strip()]
    if len(rows) == 1 and rows[0].get('foreground_validation', {}).get('status') == 'passed':
        manifest['measurement_status'] = 'foreground_recorded'
        row = rows[0]
        failures = [name for name in ['background_validation', 'jobs_validation', 'stats_validation']
                    if row.get(name) and row[name]['status'] != 'passed']
        if row.get('native_event_acknowledgements') and not row['native_event_acknowledgements']['all_acknowledged']:
            failures.append('native_event_acknowledgements')
        if failures:
            manifest['acceptance_status'] = 'negative_background_result'
            manifest['failed_checks'] = failures
            manifest['exit_code'] = 2
    if any((row.get('domain_failure_count_delta') or 0) > 0 for row in rows):
        manifest['exit_code'] = 2
        if manifest.get('measurement_status') == 'foreground_recorded':
            manifest['acceptance_status'] = 'negative_background_result'
            manifest.setdefault('failed_checks', []).append('domain_consumer_failures')
        manifest['acceptance_failure'] = 'registered domain consumer failures in the measurement window'
(run / 'manifest.json').write_text(json.dumps(manifest, indent=2) + '\n')
raise SystemExit(manifest['exit_code'])
