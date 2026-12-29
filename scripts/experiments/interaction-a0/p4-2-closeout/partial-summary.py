"""Reconcile interrupted window with post-shutdown read-only source/ledger evidence."""
import collections
import datetime
import json
import sys
from pathlib import Path

def stream(path):
    with path.open() as file:
        for row in file:
            yield json.loads(row)

def main(directory):
    raw = [r for f in directory.glob('lane-*.ndjson') for r in stream(f)]
    samples = list(stream(directory/'samples.ndjson'))
    marker = json.loads((directory/'formal-start.json').read_text())
    baseline = json.loads((directory/'baseline.json').read_text())
    readback = json.loads((directory/'partial-readback.json').read_text())
    events = list(stream(directory/'partial-events.ndjson'))
    assert len(events) == readback['source_count'] == len({e['event'] for e in events})
    expected = {a['command_id']: a for a in baseline['warmup'] + raw}
    by_command = {e['command']: e for e in events}
    assert len(by_command)==len(events)
    missing=set(expected)-set(by_command)
    extra=set(by_command)-set(expected)
    source_errors=[];ledger_errors=[];pairs={};hours=collections.Counter()
    consumed=unhanded=pending=0
    for e in events:
        data=(e['confirmation'] or {}).get('data',{})
        if not e['command'] or data.get('target_id')!=e['article'] or data.get('outcome')!='changed' or e['initiator']!=str(e['actor']):
            source_errors.append(e['event'])
        if e['command'] in expected:
            a=expected[e['command']]
            if (a['article'],a['actor'],a['action'])!=(e['article'],e['actor'],e['action']):
                source_errors.append(e['event'])
        pairs[(e['article'],e['actor'])]=e['action']=='add'
        if e['target'] is None:
            unhanded+=1
        else:
            hour=int(datetime.datetime.fromisoformat(e['at'].replace('Z','+00:00')).timestamp()//3600)
            delta=1 if e['action']=='add' else -1
            if (e['target'],e['hour'],e['delta'])!=(baseline['mapping'][e['article']],hour,delta):
                ledger_errors.append(e['event'])
            if e['consumed']:
                consumed+=1
                hours[(e['target'],hour,delta)]+=1
            else:
                pending+=1
    actual={(a['target'],a['hour']):(a['adds'],a['removes'],a['net']) for a in readback['hours']}
    exp={(t,h):(hours[(t,h,1)],hours[(t,h,-1)],hours[(t,h,1)]-hours[(t,h,-1)]) for t,h,_ in hours}
    per_target=[]
    for p in readback['projections']:
        t=p['article']
        f=sorted(a for (x,a),active in pairs.items() if x==t and active)
        s=p['stats'];v=p['preview']
        per_target.append(dict(article=t,fact_ok=f==p['facts'],
            stats_ok=s is not None and s['count']==s['cardinality']==len(f) and sorted(s['members'])==f,
            preview_ok=v is not None and [a['user_id'] for a in v['members']]==p['expected_preview'] and v['requested']==v['applied'],
            expected_fact=f))
    summary={'window_status':'invalid_observer_timeout','formal_started':True,'planned_seconds':300,
      'last_recorded_completion_s':(max(x['finished_us'] for x in raw)-marker['started_us'])/1e6,
      'raw_requests':len(raw),'recorded_successes':sum(x['ok'] for x in raw),'raw_unique_commands':len({x['command_id'] for x in raw}),
      'samples':len(samples),'last_sample_s':samples[-1]['elapsed_us']/1e6,
      'last_sample_pending':{k:v['count'] for k,v in samples[-1]['stages'].items()},
      'peak':{k:max(x['stages'][k]['count'] for x in samples) for k in samples[-1]['stages']},
      'oldest_ms':{k:max(x['stages'][k]['oldest_ms'] for x in samples) for k in samples[-1]['stages']},
      'source_count_with_warmup':len(events),'confirmed_sources_without_lane_record':len(extra),
      'missing_recorded_commands':len(missing),'source_errors':source_errors,'ledger_errors':ledger_errors,
      'analysis_unhanded':unhanded,'analysis_pending':pending,'analysis_consumed':consumed,
      'dispatcher_pending':sum(not e['dispatched'] for e in events),'stats_pending':sum(e['stats_done']!=True for e in events),
      'analysis_hours_consistent_with_consumed_events':actual==exp,
      'fact_targets_consistent':sum(x['fact_ok'] for x in per_target),
      'stats_targets_consistent':sum(x['stats_ok'] for x in per_target),
      'preview_targets_consistent':sum(x['preview_ok'] for x in per_target),
      'targets':per_target,'readback_observed_at':readback['observed_at']}
    (directory/'partial-offline-summary.json').write_text(json.dumps(summary,indent=2)+'\n')

if __name__=='__main__':
    main(Path(sys.argv[1]))
