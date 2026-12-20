#!/usr/bin/env python3
"""三种千次形态各一组，串行运行；业务排空失败是负面证据，采集失败则停止。"""
import datetime, hashlib, json, subprocess
from pathlib import Path
root = Path(__file__).resolve().parents[3]
state_path = root/'.playwright/interaction-a0/whole-cost-v2-batch-r1-state.json'
if state_path.exists():
    raise SystemExit('拒绝覆盖已有批次')
files = ['scripts/experiments/interaction-a0/'+n for n in ['runtime.exs','boundary.exs','boundary-background.exs','boundary-failures.exs','prior-state.exs','cost.exs','run-full-cost.py']]
files += ['backend/api/test/performance/interaction_a0/full_cost_test.exs']
frozen = {f:hashlib.sha256((root/f).read_bytes()).hexdigest() for f in files}
plan = [(case,group) for case,order in [('hotspot',['g0-sql','g4']),('distributed',['g4','g0-sql']),('mixed',['g0-sql','g4'])] for group in order]
state = {'status':'running','sources':frozen,'completed':[], 'plan':plan,
    'scope':'one ordered cost pair per shape; not repeated throughput matrix or complete A0 acceptance',
    'started_at':datetime.datetime.now(datetime.timezone.utc).isoformat()}
def save():
    state_path.write_text(json.dumps(state,indent=2)+'\n')
save()
for case,group in plan:
    if any(hashlib.sha256((root/f).read_bytes()).hexdigest()!=h for f,h in frozen.items()):
        state['status']='source_changed'; save(); raise SystemExit(2)
    label = f'whole-cost-v2-{group}-{case}-1000-r1'
    state.update(active=label,active_started_at=datetime.datetime.now(datetime.timezone.utc).isoformat());save()
    result = subprocess.run(['python3',str(root/'scripts/experiments/interaction-a0/run-full-cost.py'),
        '--group',group,'--case',case,'--requests','1000','--concurrency','4','--label',label],cwd=root)
    checkout = root if group=='g4' else Path('/Users/xieyiming/.codex/worktrees/interaction-a0-g0-cost/groupher')
    manifest_path = checkout/'.playwright/interaction-a0'/label/'manifest.json'
    manifest = json.loads(manifest_path.read_text())
    if manifest['status'] not in ['complete','complete_with_background_errors','complete_with_domain_retries','measured_background_failure']:
        state.update(status='stopped_by_measurement_failure',failed=label,exit_code=result.returncode);save();raise SystemExit(2)
    state['completed'].append({'label':label,'status':manifest['status'],'manifest':str(manifest_path)})
    save()
state.update(status='finished_observations',active=None,finished_at=datetime.datetime.now(datetime.timezone.utc).isoformat())
save()
