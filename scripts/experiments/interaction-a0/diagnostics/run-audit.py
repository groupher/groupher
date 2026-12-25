#!/usr/bin/env python3
"""仅在登记测试库执行独立D1/D2详细归因；旧正式窗口只读。"""
import argparse, datetime, hashlib, json, os, subprocess
from pathlib import Path
p=argparse.ArgumentParser();p.add_argument('--group',choices=['g1','g0-sql'],required=True);p.add_argument('--label',required=True);p.add_argument('--candidate',action='store_true');p.add_argument('--test',choices=['sql_audit','candidate_audit','correctness','timeline','locks','read_contract']);p.add_argument('--plans',action='store_true');p.add_argument('--reuse-owned-db',action='store_true');p.add_argument('--variant',choices=['original','identity','stats','combined','fact_fused'],default='fact_fused');args=p.parse_args()
main=Path('/Users/xieyiming/.codex/worktrees/interaction-async-a0/groupher')
root=main if args.group=='g1' else Path('/Users/xieyiming/.codex/worktrees/interaction-a0-g0-cost/groupher')
expected='27025a9753034cdaa73a4b31097c2248b8844998' if args.group=='g1' else 'b5735d3480f34c03f8edbb059f00a01a2c96c2e1'
head=subprocess.check_output(['git','rev-parse','HEAD'],cwd=root,text=True).strip();assert head==expected
assert args.label.replace('-','').replace('_','').isalnum() and args.label.startswith('d12-')
claim=json.loads((root/'local/dev-hub/config/database-target.json').read_text());db=claim['targets']['test']['database'];assert db.endswith('_test')
run=main/'.playwright/interaction-a0/diagnostics'/args.label;run.mkdir(parents=True,exist_ok=False)
files=[str(x.relative_to(main)) for x in (main/'scripts/experiments/interaction-a0/diagnostics').glob('*') if x.is_file()]
test_name=args.test or ('candidate_audit' if args.candidate else 'sql_audit')
test_file='backend/api/test/performance/interaction_a0/diagnostics/'+test_name+'_test.exs'
files += [test_file]
for f in files:
 if root!=main:
  dest=root/f;dest.parent.mkdir(parents=True,exist_ok=True)
  if dest.exists() and dest.read_bytes()!=(main/f).read_bytes():
   old=hashlib.sha256(dest.read_bytes()).hexdigest()
   known=any(json.loads(m.read_text()).get('sources',{}).get(f)==old for m in (main/'.playwright/interaction-a0/diagnostics').glob('*/manifest.json'))
   if not known:raise SystemExit('refuse replacing unknown diagnostic file: '+f)
  dest.write_bytes((main/f).read_bytes())
sources={f:hashlib.sha256((root/f).read_bytes()).hexdigest() for f in files}
snap=run/'sources';snap.mkdir()
for f,h in sources.items():(snap/(h+'-'+Path(f).name)).write_bytes((root/f).read_bytes())
m={'status':'preparing','created_at':datetime.datetime.now(datetime.timezone.utc).isoformat(),'root':str(root),'head':head,'database':db,'args':vars(args),'sources':sources,'background':'disabled_detailed_diagnostic_not_formal_throughput','normal_request_documents':{n:hashlib.sha256((root/'.playwright/interaction-a0/graphql'/n).read_bytes()).hexdigest() for n in ['UpvotePost.graphql','UndoUpvotePost.graphql']}}
def save():(run/'manifest.json').write_text(json.dumps(m,indent=2)+'\n')
save()
if args.reuse_owned_db:
 (run/'reset.log').write_text('Explicit reuse of the registered isolated test database; new owned fixtures; no simultaneous DB experiment.\n')
 m['reused_owned_test_database']=True;save()
else:
 with (run/'reset.log').open('w') as log:
  for action in ['drop','create','migrate']:
   r=subprocess.run(['pnpm','devhub','db',action,'--target','test'],cwd=root,stdout=log,stderr=subprocess.STDOUT)
   if r.returncode:m.update(status='reset_failed',action=action,exit_code=r.returncode);save();raise SystemExit(r.returncode)

env=os.environ.copy();env.update(MIX_ENV='test',TEST_REF_ISOLATED='1',D12_GROUP=args.group,D12_VARIANT=args.variant,D12_CAPTURE_PLANS='1' if args.plans else '0',D12_TIMELINE_REPORT=str(run/'timeline.ndjson'),D12_CORRECTNESS_REPORT=str(run/'branches.ndjson'),D12_LOCK_REPORT=str(run/'locks.ndjson'),D12_READ_CONTRACT_REPORT=str(run/'read-contract.ndjson'),D12_AUDIT_REPORT=str(run/'requests.ndjson'),SCENARIO_GRAPHQL_DIR=str(root/'.playwright/interaction-a0/graphql'))
with (run/'runner.log').open('w') as log:
 r=subprocess.run(['mix','test',test_file.removeprefix('backend/api/'),'--include','performance'],cwd=root/'backend/api',env=env,stdout=log,stderr=subprocess.STDOUT)
m.update(status='passed' if r.returncode==0 else 'failed',exit_code=r.returncode,finished_at=datetime.datetime.now(datetime.timezone.utc).isoformat());save();print(json.dumps({'path':str(run),'status':m['status'],'exit':r.returncode}),flush=True);raise SystemExit(r.returncode)
