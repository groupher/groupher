"""Freeze and run the two registered P4.2 windows, serially, without replacement."""
import argparse
import datetime
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys

ROOT=Path(__file__).resolve().parents[4]
DOC = ROOT/'docs/feature/interaction/roadmap/async-reaction-stats-a0'
BASE = ROOT/'.playwright/interaction-a0'
CODE = ROOT/'scripts/experiments/interaction-a0/p4-2'
HEAD = '27025a9753034cdaa73a4b31097c2248b8844998'
DATABASE = 'groupher_groupher_d6af7f10_d6af7f107ce11860_test'
PLAN=[{'index':1,'name':'hotspot','targets':1},{'index':2,'name':'distributed','targets':64}]

def digest(p):
    return hashlib.sha256(p.read_bytes()).hexdigest()

def save(p,x):
    tmp=p.with_suffix('.tmp')
    tmp.write_text(json.dumps(x,indent=2,ensure_ascii=False)+'\n')
    tmp.replace(p)

def sources():
    head=subprocess.check_output(['git','rev-parse','HEAD'],cwd=ROOT,text=True).strip()
    assert head==HEAD
    claim=json.loads((ROOT/'local/dev-hub/config/database-target.json').read_text())
    assert claim['targets']['test']['database']==DATABASE
    frozen=json.loads((DOC/'core-architecture/evidence/frozen-contract.json').read_text())['sources']['A']['files']
    p3=json.loads((DOC/'p3-joint-consumption/evidence/manifest.json').read_text())['source_hashes']
    p41=json.loads((DOC/'p4-1-auto-consumption/evidence/manifest.json').read_text())['new_files']
    for name,sha in {**frozen,**p3,**p41}.items():
        assert digest(ROOT/name)==sha,name
    paths=list(CODE.glob('*.py'))+list(CODE.glob('*.exs'))
    paths += [ROOT/'backend/api/test/performance/interaction_a0/p4_2/sustained_test.exs', ROOT/'scripts/experiments/interaction-a0/test-response.exs',DOC/'evidence/decision-budget-v1.json']
    return {**frozen,**p3,**p41,**{str(p.relative_to(ROOT)):digest(p) for p in paths}}

def run():
    ap=argparse.ArgumentParser()
    ap.add_argument('--label',required=True)
    ap.add_argument('--freeze',action='store_true')
    ap.add_argument('--preflight',default='p4-2-preflight-20261220-06')
    args=ap.parse_args()
    directory=BASE/args.label
    contract_path=directory/'contract.json'
    if args.freeze:
        assert not directory.exists()
        pre=BASE/args.preflight
        pre_report=json.loads((pre/'report.json').read_text())
        assert pre_report['preflight'] and pre_report['correctness']['valid']
        assert not (pre/'formal-start.json').exists()
        directory.mkdir()
        hashes=sources()
        for name in hashes:
            dest=directory/'source-snapshots'/name
            dest.parent.mkdir(parents=True,exist_ok=True)
            shutil.copyfile(ROOT/name,dest)
        save(contract_path,{'sources':hashes,'head':HEAD,'database':DATABASE,'preflight':str(pre),
            'preflight_report_sha256':digest(pre/'report.json'),'plan':PLAN,
            'resources':{'foreground':20,'background':2,'analysis':2,'notifier':1,'concurrency':24,
                'duration_s':300,'warmup':64,'poll_ms':50,'batch':500,'max_gaps':4096},
            'trend':'each stage and total: all three consecutive 100s block slopes positive and final block mean greater than first',
            'latency_sample':'every 100th request per lane starting with index 0; observed stats todo done / ledger handoff / consumed, upper bound observed minus request start; Preview missing per-event coverage',
            'drain':'first readback zero backlog and no in-flight lanes after fixed input deadline; 10s target / 60s maximum observation',
            'entry':'complete Plug GraphQL, fact_fused, no outer request checkout, bounded 24 actor lanes'})
        print(contract_path,flush=True)
        return
    c=json.loads(contract_path.read_text())
    assert c['sources']==sources()
    state_path=directory/'state.json'
    assert not state_path.exists()
    state={'status':'running','windows':[]}
    save(state_path,state)
    for row in c['plan']:
        if sources()!=c['sources']:
            state['status']='source_drift'; save(state_path,state); return 2
        window=directory/f"{row['index']:02}-{row['name']}"
        window.mkdir()
        record={**row,'directory':str(window),'status':'preparing'}
        state['windows'].append(record); save(state_path,state)
        env=os.environ.copy()
        env.update(MIX_ENV='test',TEST_REF_ISOLATED='1',A0_P42='1',A0_P42_MODE='formal',
                   A0_P42_TARGETS=str(row['targets']), A0_COST='1',
                   SCENARIO_GRAPHQL_DIR=str(BASE/'graphql'),A0_P42_REPORT=str(window))
        print(f"starting {row['index']}/2 {row['name']}",flush=True)
        with (window/'runner.log').open('w') as log:
            try:
                rc=subprocess.run(['mix','test','test/performance/interaction_a0/p4_2/sustained_test.exs','--include','performance'],
                    cwd=ROOT/'backend/api',env=env,stdout=log,stderr=subprocess.STDOUT,timeout=1000).returncode
            except subprocess.TimeoutExpired:
                rc=124
        record['formal_started']=(window/'formal-start.json').exists()
        record['exit_code']=rc
        report=json.loads((window/'report.json').read_text()) if (window/'report.json').exists() else {}
        if rc!=0 or not record['formal_started'] or not report or report['totals']['errors'] or not report['correctness']['source_valid'] or report['correctness']['content_errors']:
            record['status']='invalid';state['status']='stopped_invalid';save(state_path,state);return 2
        record['status']='recorded'
        record['drain_us']=report['observation']['drain_us']
        record['integrity']=report['correctness']['valid']
        save(state_path,state)
        print(f"recorded {row['index']}/2: {report['totals']['changes']} changes, drain={record['drain_us']} us, integrity={record['integrity']}",flush=True)
    state['status']='complete'
    save(state_path,state)

if __name__=='__main__':
    raise SystemExit(run())
