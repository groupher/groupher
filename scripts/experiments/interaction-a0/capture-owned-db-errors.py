#!/usr/bin/env python3
"""按成本采样 PID 与精确时间窗提取服务器日志；只读固定 2MiB 尾部，不扫描整份日志。"""
import argparse,datetime,hashlib,json,re,zoneinfo
from pathlib import Path
p=argparse.ArgumentParser();p.add_argument('run');a=p.parse_args()
run=Path(a.run).resolve();r=json.loads((run/'result.json').read_text());c=r['aggregate_cost']
owned=set(c['before']['cpu_us'])|set(c['after']['cpu_us'])
def utc(s):return datetime.datetime.fromisoformat(s.replace('Z','+00:00'))
start,end=utc(c['before']['observed_at']),utc(c['after']['observed_at'])
log=Path('/opt/homebrew/var/log/postgresql@14.log');size=log.stat().st_size;offset=max(0,size-2*1024*1024)
with log.open('rb') as f:f.seek(offset);tail=f.read().decode('utf-8',errors='replace')
pattern=re.compile(r'^(\d{4}-\d\d-\d\d \d\d:\d\d:\d\d\.\d+) CST \[(\d+)\]')
selected=[];timestamps=[];capture=False
for line in tail.splitlines():
    m=pattern.match(line)
    if m:
        timestamp=datetime.datetime.strptime(m.group(1),'%Y-%m-%d %H:%M:%S.%f').replace(tzinfo=zoneinfo.ZoneInfo('Asia/Shanghai')).astimezone(datetime.timezone.utc)
        timestamps.append(timestamp)
        capture=m.group(2) in owned and start<=timestamp<=end
    if capture:selected.append(line)
if not timestamps or (offset>0 and min(timestamps)>start):
    raise SystemExit('固定尾部不覆盖整个窗口；本次不能给完整错误数量，不自动扩大扫描')
excerpt=run/'owned-database-errors.log';meta_path=run/'owned-database-errors.json'
if excerpt.exists() or meta_path.exists():raise SystemExit('拒绝覆盖现有证据')
excerpt.write_text('\n'.join(selected)+'\n')
meta={'database':json.loads((run/'manifest.json').read_text())['database'],
    'sample_window_utc':[start.isoformat(),end.isoformat()], 'owned_backend_pids':sorted(owned,key=int),
    'deadlock_error_count':sum('ERROR:  deadlock detected' in l for l in selected),
    'user_for_update_statement_count':sum('"accounts"."users"' in l and 'FOR UPDATE' in l for l in selected),
    'bounded_tail_earliest_utc':min(timestamps).isoformat(),'source_log':str(log),
    'bounded_tail_start_offset':offset,'source_size_at_read':size,
    'excerpt':{'path':str(excerpt),'sha256':hashlib.sha256(excerpt.read_bytes()).hexdigest()},
    'interpretation':'Only complete-window messages from PIDs captured for this test DB; FOR UPDATE counts include detail repeats, not distinct executed SQL count.'}
meta_path.write_text(json.dumps(meta,indent=2)+'\n')
print(json.dumps({k:meta[k] for k in ['deadlock_error_count','user_for_update_statement_count']}))
