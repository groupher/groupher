#!/usr/bin/env python3
"""逐请求离线重算冻结窗口的主要吞吐与延迟，生成配对表（不运行实验）。"""
import argparse
import json
import math
import statistics
from pathlib import Path
from collections import Counter

def quantile(values, fraction):
    values = sorted(values)
    return values[max(0, math.ceil(len(values) * fraction) - 1)] / 1000 if values else None

def summarize(row):
    directory = Path(row['directory'])
    report_path = directory / 'report.ndjson'
    if not report_path.exists():
        return {**row, 'missing_report': True}
    report = json.loads(report_path.read_text().splitlines()[0])
    attempts = report['attempts']
    sent = [a for a in attempts if isinstance(a.get('request_started_us'), int)]
    complete = [a for a in sent if isinstance(a.get('finished_us'), int)]
    start, end = report['window_start_us'], report['window_end_us']
    changed = [a for a in complete if start <= a['finished_us'] < end and a['actual_change'] == 1
               and (a['execution_path'] == 'command.committed' or a['status'] == 200 and not a['errors'])]
    throughput = len(changed) / (report['window_ms'] / 1000)
    if abs(throughput - report['changes_per_second']) > 1e-7:
        raise RuntimeError('throughput recomputation mismatch: ' + row['label'])
    segments = [sum(start + i * 5_000_000 <= a['finished_us'] < start + (i+1)*5_000_000 for a in changed) / 5
                for i in range(6)]
    durations = [a['total_us'] for a in complete if isinstance(a.get('total_us'), int)]
    evidence = report.get('async_evidence') or {}
    before, after = report.get('initial_publications') or {}, evidence.get('publications') or {}
    publications = {k: after[k] - before[k] for k in before if k in after}
    workers = {}
    for phase in ('before','after'):
        for item in report.get('workers_' + phase, []):
            job = workers.setdefault(item['queue'], {'attempts':0,'retries':0})
            for key in job:
                job[key] += (1 if phase == 'after' else -1) * (item.get(key) or 0)
    end_backlog = report.get('end_backlog') or {}
    ages = {}
    if end_backlog.get('sampled_at'):
        from datetime import datetime
        now = datetime.fromisoformat(end_backlog['sampled_at'].replace('Z','+00:00'))
        for key in ['oldest_dispatch_at','oldest_stats_at','oldest_preview_at']:
            value = end_backlog.get(key)
            ages[key] = (now - datetime.fromisoformat(value.replace('Z','+00:00'))).total_seconds() if value else 0
    return {**row,'throughput':throughput,'request_throughput':report['requests_per_second'],
            'p50_ms':quantile(durations,.5),'p95_ms':quantile(durations,.95),'p99_ms':quantile(durations,.99),
            'sent':len(sent),'completed':len(complete),'completed_after':report['completed_after_window'],
            'changed_total':sum(a.get('actual_change') == 1 for a in sent),'changed_in_window':len(changed),
            'errors':sum(bool(a.get('errors')) or a.get('status') != 200 for a in sent),
            'unresolved':report['unresolved_count'],'timeouts':report['client_timeout_count'],
            'supply_exhausted':report['pool_exhausted_before_deadline'],
            'five_sec_changes_per_second':segments,'background_validation':report.get('background_validation'),
            'background_drain_s':report['background_drain_us']/1e6 if report['background_drain_us'] is not None else None,
            'background_observed_s':report['background_observed_us']/1e6 if report['background_observed_us'] is not None else None,
            'final_backlog':report['final_backlog'],'end_backlog':end_backlog,'sampled_end_oldest_s':ages,
            'foreground_validation':report['foreground_validation'],'stats_validation':report['stats_validation']['status'],
            'native_events':report.get('native_event_acknowledgements'),'async_events':evidence.get('events'),
            'event_identity_valid':evidence.get('event_identity_valid'),'preview_valid':evidence.get('preview_valid'),
            'publications':publications,'workers_attempts_and_retries':workers,
            'stats_visible_p95_p99':None,'preview_visible_p95_p99':None,
            'native_preview_valid':all(item['valid'] for item in report.get('native_preview') or []) if row['group']=='S' else None,
            'cost':report.get('aggregate_cost')}

def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('matrix',type=Path)
    args=parser.parse_args()
    state=json.loads((args.matrix/'state.json').read_text())
    rows=[summarize(row) for row in state['windows']]
    pairs=[]
    for case in ['hotspot','distributed']:
        for round_ in range(1,4):
            pair={r['group']:r for r in rows if r['case']==case and r['round']==round_ and 'throughput' in r}
            if len(pair)!=2: continue
            a,s=pair['A'],pair['S']
            ratios={k:a[k]/s[k] for k in ('throughput','p95_ms','p99_ms') if s[k]}
            limits={'throughput':1.10,'p95_ms':.85,'p99_ms':1.0} if case=='hotspot' else {'throughput':.95,'p95_ms':1.10}
            passed=all(ratios[k]>=v if k=='throughput' else ratios[k]<=v for k,v in limits.items())
            pairs.append({'case':case,'round':round_,'ratios':ratios,'passed':passed})
    medians={}
    for case in ('hotspot','distributed'):
        groups={g:[r for r in rows if r['case']==case and r['group']==g and 'throughput' in r] for g in ['S','A']}
        if all(groups.values()):
            medians[case]={g:{k:statistics.median(r[k] for r in group) for k in ('throughput','p95_ms','p99_ms')}
                          for g,group in groups.items()}
    result={'status':state['status'],'formal_started':sum(r.get('formal_started',False) for r in rows),
            'windows':rows,'pairs':pairs,'medians':medians}
    (args.matrix/'summary.json').write_text(json.dumps(result,indent=2)+'\n')
    print(json.dumps({'status':result['status'],'formal_started':result['formal_started'],'pairs':pairs,'medians':medians},indent=2))

if __name__=='__main__':
    main()
