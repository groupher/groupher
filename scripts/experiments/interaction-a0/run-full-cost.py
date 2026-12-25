#!/usr/bin/env python3
"""真实业务与后台全成本采样；每次重置归属已核验的独立 test 库，保留超限负面结果。"""
import argparse, datetime, hashlib, json, os, re, subprocess
from pathlib import Path
main = Path(__file__).resolve().parents[3]
roots = {'g4':main, 'g0-sql':Path('/Users/xieyiming/.codex/worktrees/interaction-a0-g0-cost/groupher')}
p = argparse.ArgumentParser()
p.add_argument('--group', choices=roots, required=True)
p.add_argument('--case', choices=['hotspot','distributed','mixed','sparse'], required=True)
p.add_argument('--requests', type=int, default=1000)
p.add_argument('--concurrency', type=int, default=4)
p.add_argument('--label', required=True)
a = p.parse_args()
if not re.fullmatch(r'[a-z0-9-]+',a.label) or not 1 <= a.requests <= 1000 or not 1 <= a.concurrency <= 24:
    raise SystemExit('实验标签、数量或并发不合法')
root = roots[a.group]
expected = '27025a9753034cdaa73a4b31097c2248b8844998' if a.group=='g4' else 'b5735d3480f34c03f8edbb059f00a01a2c96c2e1'
sha = subprocess.check_output(['git','rev-parse','HEAD'],cwd=root,text=True).strip()
if not (root/'.git').is_file() or sha != expected:
    raise SystemExit('checkout 或基准 SHA 不匹配')
claim = json.loads((root/'local/dev-hub/config/database-target.json').read_text())
database = claim['targets']['test']['database']
if not database.startswith('groupher_') or not database.endswith('_test'):
    raise SystemExit('拒绝非 test 数据库')
run = root/'.playwright/interaction-a0'/a.label
run.mkdir(exist_ok=False,parents=True)
files = ['scripts/experiments/interaction-a0/'+f for f in ['boundary.exs','boundary-background.exs','boundary-failures.exs','runtime.exs','prior-state.exs','cost.exs']]
files += ['backend/api/test/performance/interaction_a0/full_cost_test.exs']
sources = {}
for f in files:
    content = (main/f).read_bytes()
    if (root/f).read_bytes() != content:
        raise SystemExit('实验源码不同；请先明确同步隔离测试代码')
    digest = hashlib.sha256(content).hexdigest()
    sources[f] = digest
    (run/(digest+'-'+Path(f).name)).write_bytes(content)
requests = {}
for name in ['UpvotePost.graphql','UndoUpvotePost.graphql']:
    content = (main/'.playwright/interaction-a0/graphql'/name).read_bytes()
    target = root/'.playwright/interaction-a0/graphql'/name
    if target.read_bytes() != content:
        raise SystemExit('请求字段不同')
    requests[name] = hashlib.sha256(content).hexdigest()
    (run/name).write_bytes(content)
runner_content = Path(__file__).read_bytes()
runner_digest = hashlib.sha256(runner_content).hexdigest()
(run/'run-full-cost.py').write_bytes(runner_content)
state = {'runner_sha256':runner_digest, 'status':'preparing_empty_test_database','root':str(root),'sha':sha,'database':database,
    'args':vars(a),'sources':sources,'request_documents':requests,
    'started_at':datetime.datetime.now(datetime.timezone.utc).isoformat(),
    'scope':'committed real GraphQL plus actual consumers; G4 excludes other production consumers; retention cost uses explicitly scoped simulation'}
def save():
    (run/'manifest.json').write_text(json.dumps(state,indent=2)+'\n')
save()
with (run/'database-reset.log').open('w') as log:
    for action in ['drop','create','migrate']:
        result = subprocess.run(['pnpm','devhub','db',action,'--target','test'],cwd=root,stdout=log,stderr=subprocess.STDOUT)
        if result.returncode:
            state.update(status='preparation_failed', action=action, exit_code=result.returncode)
            save()
            raise SystemExit(result.returncode)
state['status'] = 'running'
save()
env = os.environ | {'MIX_ENV':'test','TEST_REF_ISOLATED':'1','A0_COST':'1','A0_FULL_COST':'1',
    'A0_GROUP':a.group,'A0_COST_CASE':a.case,'A0_COST_REQUESTS':str(a.requests),
    'A0_COST_CONCURRENCY':str(a.concurrency),'A0_FULL_COST_REPORT':str(run/'result.json'),
    'SCENARIO_GRAPHQL_DIR':str(root/'.playwright/interaction-a0/graphql')}
with (run/'runner.log').open('w') as log:
    result = subprocess.run(['mix','test','test/performance/interaction_a0/full_cost_test.exs','--include','performance'],
        cwd=root/'backend/api',env=env,stdout=log,stderr=subprocess.STDOUT)
state.update(exit_code=result.returncode,finished_at=datetime.datetime.now(datetime.timezone.utc).isoformat())
log = (run/'runner.log').read_text()
report = run/'result.json'
if report.exists():
    measured = json.loads(report.read_text())
    state['background_drain_status'] = measured['background_drain_status']
    state['valid_changes'] = measured['valid_changes']
    if result.returncode==0 and re.search(r'Result: 1 passed',log) and measured.get('validation_status')=='complete_with_retention_scope':
        state['status'] = 'complete'
        domain_failures = measured['background_observation'].get('consumer_progress', {}).get('failure_count', 0)
        if domain_failures > 0:
            state['status'] = 'complete_with_domain_retries'
        if any(word in log for word in ['too_many_connections','failed to connect']):
            state['status']='invalid_background_error'
        elif '[error]' in log:
            state['status']='complete_with_background_errors' if re.search(r'40P01|deadlock_detected',log) else 'invalid_background_error'
    elif result.returncode and measured['background_drain_status']=='observation_timeout' and 'partial cost and owned backlog persisted' in log:
        state['status'] = 'measured_background_failure'
    else:
        state['status']='failed_after_partial_artifact'
else:
    state['status']='failed_without_measurement'
if hashlib.sha256(Path(__file__).read_bytes()).hexdigest()!=runner_digest or any(hashlib.sha256((root/f).read_bytes()).hexdigest()!=h for f,h in sources.items()):
    state['status']='source_changed'
save()
print(json.dumps({'run':str(run),'status':state['status'],'exit_code':result.returncode}))
raise SystemExit(0 if state['status'] in ['complete','complete_with_background_errors','complete_with_domain_retries'] else 2)
