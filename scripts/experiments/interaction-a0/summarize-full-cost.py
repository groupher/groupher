#!/usr/bin/env python3
"""汇总千次全成本的明确范围与失败记录，不把未完成工作当成可比完成成本。"""
import argparse,hashlib,json,math,re
from collections import Counter
from pathlib import Path
root = Path(__file__).resolve().parents[3]
parser = argparse.ArgumentParser()
parser.add_argument('--state', default='.playwright/interaction-a0/whole-cost-v2-batch-r1-state.json')
parser.add_argument('--output', default='docs/feature/interaction/roadmap/async-reaction-stats-a0/evidence/whole-cost-v2-result.json')
parser.add_argument('--expected', type=int, default=6)
args = parser.parse_args()
state_path = root/args.state
state = json.loads(state_path.read_text())
if state['status'] != 'finished_observations' or len(state['completed']) != args.expected:
    raise SystemExit('要求的成本观察尚未结束，拒绝生成最终索引')
output = root/args.output
if output.exists():
    raise SystemExit('拒绝覆盖已有证据')
def artifact(path):
    return {'path':str(path), 'sha256':hashlib.sha256(path.read_bytes()).hexdigest()}
def total_metric(samples,key):
    values = [s.get(key) for s in samples]
    return None if any(v is None for v in values) else sum(values)
def sql_summary(sample):
    rows = sample['sql']
    by_repo = {repo:sum(r['sql_count'] for r in rows if r['repo']==repo) for repo in {r['repo'] for r in rows}}
    return {'sql_count':sum(r['sql_count'] for r in rows), 'sql_by_repo':by_repo,
        'query_us_known_sum':sum(r['query_us'] or 0 for r in rows) if any(r['query_time_samples']>0 for r in rows) else None,
        'query_time_samples':sum(r['query_time_samples'] for r in rows),
        'queue_us_known_sum':sum(r['queue_us'] or 0 for r in rows) if any(r['queue_time_samples']>0 for r in rows) else None,
        'queue_time_samples':sum(r['queue_time_samples'] for r in rows),
        'modified_rows_known_sum':sum(r['modified_rows'] or 0 for r in rows) if any(r['modified_row_samples']>0 for r in rows) else None,
        'modified_row_samples':sum(r['modified_row_samples'] for r in rows),
        'cpu_observed_us':sample['database_session_cpu_us'],
        'cpu_quantization_bounds_us':sample['cpu_quantization_bounds_us'],
        'cpu_coverage':sample['cpu_coverage'],
        'wal_shared_cluster_delta_bytes':sample['wal_shared_cluster_delta_bytes']}
rows=[]
for completed in state['completed']:
    manifest_path=Path(completed['manifest']);run=manifest_path.parent
    manifest=json.loads(manifest_path.read_text());r=json.loads((run/'result.json').read_text())
    core=r['aggregate_cost'];cleanup=r.get('cleanup_cost')
    samples=[core] + ([cleanup['receipt_compaction'],cleanup['eligible_retention_delete']] if cleanup else [])
    complete=r['background_drain_status']=='drained' and r['validation_status']=='complete_with_retention_scope'
    before=core['before']['storage'];after=samples[-1]['after']['storage']
    a={x['namespace']:x['bytes'] for x in before['relations_by_namespace']}
    b={x['namespace']:x['bytes'] for x in after['relations_by_namespace']}
    attempts=sorted(x['elapsed_us'] for x in r['attempts'])
    log=(run/'runner.log').read_text()
    observation=r['background_observation']
    if 'events' in observation:
        events=observation['events']
        observation={k:v for k,v in observation.items() if k!='events'} | {'event_count':len(events),
            'event_status_counts':dict(Counter(e['status'] for e in events)),
            'event_error_counts':dict(Counter(e['last_error_code'] or 'none' for e in events)),
            'event_attempt_counts':dict(Counter(str(e['attempts']) for e in events))}
    result={'group':r['group'],'case':r['case'],'status':manifest['status'],'complete_in_measured_scope':complete,
        'valid_changes':r['valid_changes'],'target_count':r['target_count'],'frontend_us':r['frontend_us'],
        'request_p50_us':attempts[math.ceil(len(attempts)*.5)-1], 'request_p95_us':attempts[math.ceil(len(attempts)*.95)-1],
        'request_p99_us':attempts[math.ceil(len(attempts)*.99)-1],
        'background_drain_us':r['background_drain_us'],'background_observation':observation,
        'phases':{'foreground_plus_background':sql_summary(core)},
        'observed_sql_count':sum(x['sql_count'] for s in samples for x in s['sql']),
        'completed_cost_sql_per_change':sum(x['sql_count'] for s in samples for x in s['sql'])/r['valid_changes'] if complete else None,
        'observed_cpu_us':total_metric(samples,'database_session_cpu_us'),
        'completed_cost_cpu_us_per_change':total_metric(samples,'database_session_cpu_us')/r['valid_changes'] if complete and total_metric(samples,'database_session_cpu_us') is not None else None,
        'storage':{'database_bytes_before':before['database_bytes'],'database_bytes_after':after['database_bytes'],
            'database_delta_bytes':after['database_bytes']-before['database_bytes'],
            'namespace_relation_delta_bytes':{k:b.get(k,0)-a.get(k,0) for k in set(a)|set(b) if b.get(k,0)!=a.get(k,0)},
            'scope':after['scope']},
        'cleanup_deleted':cleanup['deleted'] if cleanup else None,
        'log_deadlock_code_mentions':len(re.findall('40P01|deadlock_detected',log)),
        'log_exunit_result':re.findall(r'Result: [^\n]+',log),
        'artifacts':[artifact(manifest_path),artifact(run/'result.json'),artifact(run/'runner.log')],
        'limitations':r['limitations']}
    pg_errors=run/'owned-database-errors.json'
    if pg_errors.exists():
        result['owned_database_errors']=json.loads(pg_errors.read_text())
        result['artifacts'].append(artifact(pg_errors))
    if cleanup:
        result['phases']['receipt_compaction']=sql_summary(cleanup['receipt_compaction'])
        result['phases']['eligible_retention_delete']=sql_summary(cleanup['eligible_retention_delete'])
    rows.append(result)
output.write_text(json.dumps({'status':'completed_cost_observations','rows':rows,'sources':state['sources'],
    'artifacts':[artifact(state_path)],'limitations':['每种形态只有一轮；仅在包含两组时构成单轮成本对照，未作为三组正式吞吐矩阵或策略胜负结论。',
    'G4 只有 Dispatcher/Stats/Preview，未覆盖完整 Notification/Achievement/Analysis/Ticket，不能把全部成本差归因于统计锁。',
    'Receipt 真实保留期入口和有界实验 GC 已计入；未确认的发布事件保留，不伪造生产清理完整。',
    'WAL 是共享集群滞后统计，不能归因到本次有效互动。',
    'CPU 是隔离测试库稳定匹配 backend 的10ms精度采样，零观测不等于零成本；缺失进程与全局 CPU 不在范围。',
    '物理字节包含索引、TOAST、死元组及空闲页，删除后未执行 VACUUM FULL，不等于最终稳定存储量。',
    '后台超限样本仅提供实际观察成本与持久状态；完成后每次成本为空，不补零、不与完成样本算收益比。']},ensure_ascii=False,indent=2)+'\n')
print(output)
