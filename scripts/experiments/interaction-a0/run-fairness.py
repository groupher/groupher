#!/usr/bin/env python3
"""串行真实领域公平性专项；百万级必须显式选择，不作为默认数据量。"""
import argparse, datetime, hashlib, json, os, re, subprocess
from pathlib import Path
root = Path(__file__).resolve().parents[3]
p = argparse.ArgumentParser()
p.add_argument('--backlog', type=int, choices=[1000, 10000, 1000000], default=1000)
p.add_argument('--million', action='store_true')
p.add_argument('--label', required=True)
a = p.parse_args()
if a.backlog == 1000000 and not a.million:
    raise SystemExit('百万专项必须显式 --million')
if not re.fullmatch(r'[a-z0-9-]+', a.label):
    raise SystemExit('标签仅小写字母、数字和横线')
folder = root / '.playwright/interaction-a0'
report = folder / (a.label + '.json')
state_path = folder / (a.label + '-state.json')
if state_path.exists() or report.exists() or report.with_suffix('.json.ndjson').exists():
    raise SystemExit('拒绝覆盖已有实验')
env = os.environ | {'MIX_ENV':'test', 'TEST_REF_ISOLATED':'1', 'A0_FAIRNESS':'1',
    'A0_FAIRNESS_BACKLOG':str(a.backlog), 'A0_FAIRNESS_MILLION':'1' if a.million else '0',
    'A0_FAIRNESS_REPORT':str(report), 'SCENARIO_GRAPHQL_DIR':str(folder/'graphql')}
command = ['mix', 'format', '../../scripts/experiments/interaction-a0/fairness.exs',
    '../../scripts/experiments/interaction-a0/boundary-background.exs',
    'test/performance/interaction_a0/fairness_test.exs']
subprocess.run(command, cwd=root/'backend/api', env=env, check=True)
files = ['scripts/experiments/interaction-a0/'+f for f in ['fairness.exs','boundary-background.exs','boundary-failures.exs','boundary.exs','runtime.exs']]
files += ['backend/api/test/performance/interaction_a0/fairness_test.exs', 'scripts/experiments/interaction-a0/run-fairness.py']
state = {'status':'running', 'backlog':a.backlog,
    'started_at':datetime.datetime.now(datetime.timezone.utc).isoformat(), 'sources':{}}
for f in files:
    content = (root/f).read_bytes()
    digest = hashlib.sha256(content).hexdigest()
    state['sources'][f] = digest
    (folder/'source-snapshots'/(digest+'-'+Path(f).name)).write_bytes(content)
def save():
    state_path.write_text(json.dumps(state, indent=2)+'\n')
save()
with (folder/(a.label+'.log')).open('w') as log:
    result = subprocess.run(['mix','test','test/performance/interaction_a0/fairness_test.exs','--include','performance'],
        cwd=root/'backend/api', env=env, stdout=log, stderr=subprocess.STDOUT)
state['exit_code'] = result.returncode
state['finished_at'] = datetime.datetime.now(datetime.timezone.utc).isoformat()
if result.returncode:
    state['status'] = 'failed'
else:
    passed = re.search(r'Result: (\d+) passed', (folder/(a.label+'.log')).read_text())
    valid = passed and passed.group(1) == '1' and report.exists()
    if valid:
        rows = json.loads(report.read_text())['rows']
        valid = len(rows) == 2 and all(r['backlog_events'] == a.backlog and r['fixture_cleanup']['events'] == r['total_source_events'] for r in rows)
    state['status'] = 'complete' if valid else 'invalid_result'
if any(hashlib.sha256((root/f).read_bytes()).hexdigest() != h for f,h in state['sources'].items()):
    state['status'] = 'source_changed'
save()
raise SystemExit(0 if state['status'] == 'complete' else 2)
