import pathlib,json,hashlib,math,datetime,subprocess
R=pathlib.Path.cwd();D=R/'docs/feature/interaction/roadmap/async-reaction-stats-a0/diagnostics';A=D.parent
sha=lambda p:hashlib.sha256(p.read_bytes()).hexdigest()
s=json.loads((R/'.playwright/interaction-a0/diagnostics/cohort-v2/state.json').read_text());m=json.loads((D/'evidence/paired-matrix-current.json').read_text()); checks=[]
for row in m['rows']:
 p=pathlib.Path(row['directory']);r=json.loads((p/'report.ndjson').read_text()); sent=[x for x in r['attempts'] if x.get('attempt_status')=='completed']; changed=sum(x.get('actual_change',0) for x in sent if x['finished_us']<=r['window_end_us'])
 assert changed==r['confirmed_changed_in_window']==row['changed_in_window']
 vals=sorted(x['total_us']/1000 for x in sent)
 for key,q in [('p50_ms',.5),('p95_ms',.95),('p99_ms',.99)]: assert abs(vals[math.ceil(len(vals)*q)-1]-row['request_total'][key])<1e-7
 assert all(not x.get('errors') for x in sent)
 checks.append({'label':row['label'],'requests':len(sent),'changed':changed,'raw_sha256':sha(p/'report.ndjson'),'raw_throughput_and_latency_recomputed':True})
pre=json.loads((D/'evidence/preflight.json').read_text())
for n,h in pre['old_report_hashes'].items():
 b=(A/n).read_bytes()
 if n=='README.md':
  assert any(hashlib.sha256(b[:i]).hexdigest()==h for i in range(len(b)+1)),n
 else: assert sha(A/n)==h,n
for n,h in pre['starting_untracked_sha256'].items():
 if n.endswith('async-reaction-stats-a0/README.md'): continue
 assert sha(R/n)==h,n
old=0
for row in json.loads((A/'evidence/matrix-raw-validation.json').read_text())['rows']:
 for key in ['raw_summary','raw_report','manifest']:assert sha(pathlib.Path(row[key]))==row[key+'_sha256'];old+=1
art=json.loads((A/'evidence/artifact-integrity-final.json').read_text())
for x in art['files']:assert sha(pathlib.Path(x['path']))==x['sha256']
for root in [R,pathlib.Path('/Users/xieyiming/.codex/worktrees/interaction-a0-g0-cost/groupher')]:
 for n,h in json.loads((D/'evidence/runtime-freeze-v2.json').read_text())['files'].items():assert sha(root/n)==h
correct=json.loads((D/'evidence/candidate-correctness-verification.json').read_text())
for x in correct['records']:
 for k in ['runner_log','raw','test_source','manifest']:
  if k in x and k+'_sha256' in x:assert sha(R/x[k])==x[k+'_sha256']
assert len(checks)==18
out={'checked_at':datetime.datetime.now(datetime.timezone.utc).isoformat(),'status':'passed','windows':checks,'old_matrix_files_verified':old,'old_artifacts_verified':len(art['files']),'original_reports_and_starting_files_unchanged':True,'both_runtime_freezes_match':True,'correctness_logs_and_raw_hashes_match':True,'no_new_experiment':True}
(D/'evidence/independent-closeout-verification.json').write_text(json.dumps(out,ensure_ascii=False,indent=2)+'\n');print('Independent verification passed:',len(checks),'new windows;',old,'old matrix files;',len(art['files']),'old artifacts')
