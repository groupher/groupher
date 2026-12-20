"""Recompute every window from lane streams, sampled backlogs and independent DB reconciliation."""
import argparse
import collections
import hashlib
import json
import math
from pathlib import Path
import statistics

def load(p):
    return json.loads(p.read_text())

def stream(p):
    with p.open() as f:
        for line in f:
            yield json.loads(line)

def percentile(values,p):
    values=sorted(values)
    return values[max(0,math.ceil(p*len(values))-1)] if values else None

def latency(rows):
    v=[(r['finished_us']-r['started_us'])/1000 for r in rows]
    return {k:percentile(v,p) for k,p in [('p50_ms',.5),('p95_ms',.95),('p99_ms',.99)]}

def trend(samples,key):
    def values(row):
        return row['pending_units'] if key=='total' else row['stages'][key]['count']
    result=[]
    for block in range(3):
        points=[(s['elapsed_us']/1e6,values(s)) for s in samples if block*100<=s['elapsed_us']/1e6<(block+1)*100]
        if not points:
            result.append(dict(block=block,samples=0,slope=None));continue
        times,ys=zip(*points); x,y=statistics.mean(times),statistics.mean(ys)
        den=sum((t-x)**2 for t in times)
        slope=sum((t-x)*(v-y) for t,v in points)/den if den else None
        result.append(dict(block=block,samples=len(points),mean=y,slope=slope,peak=max(ys),last=ys[-1]))
    persistent=all(b.get('slope') is not None and b['slope']>0 for b in result) and result[-1]['mean']>result[0]['mean']
    return dict(blocks=result,persistent_growth=persistent,peak=max((values(s) for s in samples),default=None),last=values(samples[-1]) if samples else None)

def job_counts(rows):
    c=collections.defaultdict(lambda: collections.Counter())
    for r in rows:
        c[{'dispatch':'a0_boundary_dispatch','stats':'a0_boundary_stats','preview':'a0_boundary_preview'}.get(r['queue'].split('_')[-1],r['queue'])]['jobs']+=r['count']
        c[{'dispatch':'a0_boundary_dispatch','stats':'a0_boundary_stats','preview':'a0_boundary_preview'}.get(r['queue'].split('_')[-1],r['queue'])]['attempts']+=r['attempts']
        c[{'dispatch':'a0_boundary_dispatch','stats':'a0_boundary_stats','preview':'a0_boundary_preview'}.get(r['queue'].split('_')[-1],r['queue'])]['retries']+=max(0,r['attempts']-r['count'])
        if r['state']!='completed': c[{'dispatch':'a0_boundary_dispatch','stats':'a0_boundary_stats','preview':'a0_boundary_preview'}.get(r['queue'].split('_')[-1],r['queue'])]['not_completed']+=r['count']
    return c

def target_fairness(report, changed, samples, start, deadline):
    counts=collections.Counter(row['article'] for row in changed)
    actions=collections.Counter((row['article'],row['action']) for row in changed)
    initial={row['article']:row['revision'] for row in report['baseline_publications']['stats']}
    final={row['article']:row['revision'] for row in report['final_publications']['stats']}
    prev_initial={row['article']:row['generation'] for row in report['baseline_publications']['preview']}
    prev_final={row['article']:row['generation'] for row in report['final_publications']['preview']}
    result=[]
    for target in sorted(initial):
        previous=initial[target]
        previous_sample_start=start
        first=None
        last_advance_lower=start
        max_gap_upper=0
        peak_oldest=0
        pending_run=None
        pending_longest_observed=0
        end_revision=previous
        end_preview=prev_initial[target]
        for sample in samples:
            stats={row['article']:row['revision'] for row in sample['target_stats']}
            previews={row['article']:row['applied'] for row in sample['target_preview']}
            rev=stats.get(target,previous)
            end_preview=previews.get(target,end_preview)
            pending=next((row for row in sample['stages']['stats']['targets'] if row['article']==target),None)
            if pending:
                stamp=datetime_from(sample['observed_at'])
                age=max(0,(stamp-datetime_from(pending['oldest'])).total_seconds()*1000)
                peak_oldest=max(peak_oldest,age)
                if pending_run is None or rev!=previous: pending_run=sample['at_us']
                pending_longest_observed=max(pending_longest_observed,(sample['at_us']-pending_run)/1000)
            else: pending_run=None
            if rev>previous:
                if first is None: first=(sample['at_us']-start)/1000
                max_gap_upper=max(max_gap_upper,(sample['at_us']-last_advance_lower)/1000)
                last_advance_lower=previous_sample_start
            previous_sample_start=sample['probe_started_us']
            previous=rev
            end_revision=rev
        max_gap_upper=max(max_gap_upper,(deadline-last_advance_lower)/1000)
        result.append(dict(article=target,inputs=counts[target],adds=actions[(target,'add')],removes=actions[(target,'remove')],
          stats_input_revision_delta=end_revision-initial[target],stats_final_revision_delta=final[target]-initial[target],
          preview_input_applied_delta=end_preview-prev_initial[target],preview_final_generation_delta=prev_final[target]-prev_initial[target],
          first_advance_observed_ms=first,longest_no_advance_upper_ms=max_gap_upper,
          longest_observed_pending_no_advance_lower_ms=pending_longest_observed,oldest_pending_sample_ms=peak_oldest))
    groups={}
    ranges=[('all',result)] if len(result)==1 else [('first25',result[:25]),('middle14',result[25:39]),('last25',result[39:])]
    for name,rows in ranges:
        groups[name]=dict(targets=len(rows),inputs=sum(x['inputs'] for x in rows),stats_input_revision_delta=sum(x['stats_input_revision_delta'] for x in rows),
          stats_final_revision_delta=sum(x['stats_final_revision_delta'] for x in rows),preview_input_applied_delta=sum(x['preview_input_applied_delta'] for x in rows),
          unadvanced=sum(x['stats_input_revision_delta']==0 for x in rows),worst_oldest_ms=max(x['oldest_pending_sample_ms'] for x in rows),
          worst_no_advance_upper_ms=max(x['longest_no_advance_upper_ms'] for x in rows))
    return dict(groups=groups,targets=result)

def datetime_from(s):
    from datetime import datetime
    return datetime.fromisoformat(s.replace('Z','+00:00'))

def summarize(directory):
    r=load(directory/'report.json')
    raw=[row for file in sorted(directory.glob('lane-*.ndjson')) for row in stream(file)]
    assert len(raw)==r['totals']['sent']
    assert len({x['command_id'] for x in raw})==len(raw)
    start,deadline=r['started_us'],r['deadline_us']
    assert deadline-start==300_000_000
    assert all(start<=a['started_us']<deadline for a in raw)
    valid=[a for a in raw if a['ok']]
    changed=[a for a in valid if a['finished_us']<deadline]
    assert len(valid)==r['totals']['changes']
    segments=[]
    for i in range(10):
        first,last=start+i*30_000_000,start+(i+1)*30_000_000
        starts=[a for a in raw if first<=a['started_us']<last]
        completed=[a for a in changed if first<=a['finished_us']<last]
        targets=collections.Counter(a['article'] for a in completed)
        segments.append(dict(segment=i+1,requests_started=len(starts),changes=len(completed),changes_per_second=len(completed)/30,adds=sum(a['action']=='add' for a in completed),removes=sum(a['action']=='remove' for a in completed),
                             targets=len(targets),min_target=min(targets.values(),default=0),max_target=max(targets.values(),default=0),
                             **latency(starts)))
    rows={a['command_id']:a for a in valid}
    warm={a['command_id']:a for a in load(directory/'baseline.json')['warmup']}
    expected=rows|warm
    received=set(); events=set(); valid_sources=0; content_errors=0; pending=0
    for x in stream(directory/'reconciled.ndjson'):
        req=expected[x['command']]
        assert x['command'] not in received
        received.add(x['command'])
        assert x['event'] not in events
        events.add(x['event'])
        source_ok=x['article']==req['article'] and x['actor']==req['actor'] and x['action']==req['action'] and x['confirmation']['data']['outcome']=='changed'
        valid_sources+=source_ok
        if not x['content_valid']: content_errors+=1
        if not x['valid']: pending+=1
    assert len(received)==len(expected)==valid_sources
    assert content_errors==r['correctness']['content_errors']==0
    samples=list(stream(directory/'samples.ndjson'))
    all_input=[s for s in samples if s['phase']=='input']
    input_samples=[s for s in all_input if s.get('sample_valid')]
    trend_data={k:trend(input_samples,k) for k in ['total','dispatcher','stats','preview','analysis_unhanded','analysis_aggregate']}
    oldest={k:max((s['stages'][k]['oldest_ms'] for s in input_samples),default=None) for k in input_samples[0]['stages']} if input_samples else {}
    vis=[]
    for f in ['visibility.ndjson','visibility-censored.ndjson']:
        if (directory/f).exists():vis.extend(stream(directory/f))
    measured={}
    for stage in ['stats','handoff','aggregate']:
        key=stage+'_observed_us'
        v=[(a[key]-a['started_us'])/1000 for a in vis if key in a]
        measured[stage]={'samples':len(v),'censored':len(vis)-len(v),'p95_upper_ms':percentile(v,.95),'p99_upper_ms':percentile(v,.99)}
    measured['preview']={'status':'unverified','reason':'no per-event coverage in merged generation publication'}
    roles=collections.defaultdict(lambda:collections.Counter())
    for x in r['costs']['sql']:
        k=x['role']
        for field in ['sql_count','query_us','queue_us','modified_rows','queue_time_samples']:
            if x.get(field) is not None: roles[k][field]+=x[field]
    for x in roles.values():
        x['sql_per_change']=x['sql_count']/len(valid)
    cpu=r['costs']['database_session_cpu_us']
    before=job_counts(r['baseline_jobs']);after=job_counts(r['final_jobs'])
    jd={}
    for k in before.keys()|after.keys():
        jd[k]={key:after[k][key]-before[k][key] for key in ['jobs','attempts','retries','not_completed']}
    def publication(group):
        return sum(x['count'] for x in r['final_publications'][group])-sum(x['count'] for x in r['baseline_publications'][group])
    m=r['observation']['final']['analysis']; b=r['baseline']['analysis']
    drain=r['observation']['drain_us']
    fairness=target_fairness(r,changed,input_samples,start,deadline)
    return dict(directory=str(directory),requests=len(raw),changes=len(valid),changes_in_window=len(changed),
        changes_per_second=len(changed)/300,requests_per_second=len(raw)/300,
        errors=len(raw)-len(valid),tail=len(raw)-len(changed),latency=latency(raw),segments=segments,
        trend=trend_data,oldest_ms=oldest,final_pending=r['observation']['final']['pending_units'],
        drain_ms=drain/1000 if drain is not None else None,
        observed_ms=r['observation'].get('observed_us',drain)/1000 if r['observation'].get('observed_us',drain) is not None else None,
        sample_count=len(input_samples),missing_samples=len(all_input)-len(input_samples),stale_samples=sum(x['analysis']['stale'] for x in input_samples),max_snapshot_age_ms=max((x['analysis']['age_us']/1000 for x in input_samples),default=None),fairness=fairness,old_scope_unchanged=r['old_scope_before']==r['old_scope_after'],old_scope=r['old_scope_before'],max_probe_ms=max(s['probe_us'] for s in samples)/1000,
        mean_probe_ms=statistics.mean(s['probe_us'] for s in samples)/1000,
        visibility=measured,visibility_selected=len(vis),role_cost=dict(roles),sql_per_change=sum(x['sql_count'] for x in roles.values())/len(valid),
        cpu_us_per_change=cpu/len(valid) if cpu is not None else None,cpu_coverage=r['costs']['cpu_coverage'],
        jobs=jd,stats_publications=publication('stats'),preview_publications=publication('preview'),
        analysis={k:m[k]-b[k] for k in ['handed','consumed','batches','aggregation_batches','checkpoints','failures']},
        analysis_max_batch=m['max_batch'],analysis_max_aggregate_batch=m['max_aggregate_batch'],
        mailbox_max=max(x['mailbox'] for x in r['lanes']),lane_memory_max=max(x['memory'] for x in r['lanes']),
        correctness_valid=r['correctness']['valid'],reconciled=len(received),pending_reconciliation=pending,
        target_count=len(r['correctness']['projections']),
        hashes={x.name:hashlib.sha256(x.read_bytes()).hexdigest() for x in directory.iterdir() if x.is_file()})

def main():
    p=argparse.ArgumentParser()
    p.add_argument('run',type=Path);args=p.parse_args()
    state=load(args.run/'state.json')
    windows=[summarize(Path(row['directory'])) for row in state['windows'] if row.get('formal_started') and (Path(row['directory'])/'report.json').exists()]
    result={'status':state['status'],'formal_started':sum(bool(r.get('formal_started')) for r in state['windows']),'windows':windows}
    (args.run/'offline-summary.json').write_text(json.dumps(result,indent=2)+'\n')
    print(json.dumps([dict(directory=w['directory'],changes_per_second=w['changes_per_second'],drain_ms=w['drain_ms'],correctness=w['correctness_valid']) for w in windows],indent=2))

if __name__=='__main__':main()
