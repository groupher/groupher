#!/usr/bin/env python3
"""把公平性原始样本压缩为可复核索引；不将单轮观察自动判为架构预算通过。"""
import argparse, datetime, hashlib, json, math
from pathlib import Path
p = argparse.ArgumentParser()
p.add_argument('label')
p.add_argument('evidence_name')
a = p.parse_args()
root = Path(__file__).resolve().parents[3]
folder = root/'.playwright/interaction-a0'
state_path = folder/(a.label+'-state.json')
state = json.loads(state_path.read_text())
if state['status'] != 'complete':
    raise SystemExit('只汇总已通过实际测试数、产物和源码核对的完整样本')
raw_path = folder/(a.label+'.json')
raw = json.loads(raw_path.read_text())
def dt(s):
    t = datetime.datetime.fromisoformat(s.replace('Z','+00:00'))
    return t if t.tzinfo else t.replace(tzinfo=datetime.timezone.utc)
def q(values, level):
    return sorted(values)[max(0, math.ceil(len(values)*level)-1)] if values else None
def artifact(path):
    return {'path':str(path.relative_to(root)), 'sha256':hashlib.sha256(path.read_bytes()).hexdigest()}
def plans(node):
    result = [{k:node[k] for k in ['Node Type','Index Name','Actual Rows','Actual Loops','Rows Removed by Filter','Heap Fetches','Shared Hit Blocks','Shared Read Blocks'] if k in node}]
    for child in node.get('Plans',[]):
        result.extend(plans(child))
    return result
rows = []
for row in raw['rows']:
    batches = {}
    for stage in ['dispatch','stats','preview']:
        services = [s for s in row['services'] if s['stage'] == stage]
        units = [s['units'] for s in services]
        batches[stage] = {'services':len(services), 'units_sum':sum(units) if stage != 'preview' else None,
            'units_p50':q(units,.5) if stage != 'preview' else None,
            'units_p95':q(units,.95) if stage != 'preview' else None,
            'units_min':min(units) if units and stage != 'preview' else None,
            'units_max':max(units) if units and stage != 'preview' else None,
            'preview_units_meaning':'captured generation; not additive event count' if stage == 'preview' else None}
    cold = []
    for target in row['cold_publications']:
        services = [s for s in row['services'] if s['stage']=='stats' and s['article_id']==target['article_id']]
        first = min(dt(s['finished_at']) for s in services)
        cold.append({'article_id':target['article_id'], 'stats_service_finished_after_first_cold_request_ms':(first-dt(row['cold_started'])).total_seconds()*1000,
            'preview_timestamp_after_first_cold_request_ms':(dt(target['published_at'])-dt(row['cold_started'])).total_seconds()*1000,
            'dto_members':len(target['members'])})
    rows.append({k:row[k] for k in ['strategy','run','backlog_events','synthetic_hot_appended','total_source_events','first_visible_observation_us','stop_input_drain_us','background_sql_count','background_query_us','background_modified_rows','dispatch_lanes','fixture_cleanup']} |
        {'batches':batches,'cold':cold,
         'ordinary_baseline':{'n':len(row['ordinary_read_baseline_us']),'p50_us':q(row['ordinary_read_baseline_us'],.5),'p95_us':q(row['ordinary_read_baseline_us'],.95)},
         'ordinary_during_input':{'n':len(row['ordinary_read_during_input_us']),'p50_us':q(row['ordinary_read_during_input_us'],.5),'p95_us':q(row['ordinary_read_during_input_us'],.95)},
         'next_target_plan_nodes':plans(row['next_target_plan'][0]['Plan'])})
output = root/'docs/feature/interaction/roadmap/async-reaction-stats-a0/evidence'/a.evidence_name
if output.exists():
    raise SystemExit('拒绝覆盖证据')
output.write_text(json.dumps({'status':'verified_prototype_pair', 'rows':rows, 'sources':state['sources'],
    'artifacts':[artifact(raw_path),artifact(state_path),artifact(folder/(a.label+'.log'))],
    'limitations':raw['limitations']+['Stored publication timestamps and service-finish times precede outer transaction commit; not exact visibility latency.',
    'Visible-observation duration starts after scanner setup; no UTC observation instant was stored, so it is not an exact cold-request-to-visibility budget check.',
    'Five ordinary baseline reads include first-query warm-up; do not classify ordinary-read budget from this pair.',
    'Background SQL includes instrumentation writes and database probes; not total cost per effective interaction.']},ensure_ascii=False,indent=2)+'\n')
print(output)
