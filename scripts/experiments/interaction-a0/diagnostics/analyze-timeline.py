#!/usr/bin/env python3
"""从逐PID调用区间生成请求阶段分布；并行/嵌套区间取并集，不累加p95。"""
import collections
import json
import math
from pathlib import Path

MAIN=Path('/Users/xieyiming/.codex/worktrees/interaction-async-a0/groupher')
DOC=MAIN/'docs/feature/interaction/roadmap/async-reaction-stats-a0/diagnostics'
RAW=MAIN/'.playwright/interaction-a0/diagnostics'

def union(intervals):
    out=[]
    for start,end in sorted(intervals):
        if end < start: continue
        if out and start <= out[-1][1]:out[-1][1]=max(out[-1][1],end)
        else:out.append([start,end])
    return out

def length(intervals):return sum(b-a for a,b in union(intervals))


def clip(intervals, begin, end):
    return [[max(a, begin), min(b, end)] for a, b in intervals if max(a, begin) < min(b, end)]


def connection_metrics(intervals, begin, end, queries):
    clipped = clip(intervals, begin, end)
    merged = union(clipped)
    held = length(merged)
    covered = length([[max(a,c),min(b,d)] for a,b in merged for c,d in union(queries)
                      if max(a,c)<min(b,d)])
    return held, sum(b-a for a,b in clipped), max(0, held-covered), clipped


def query_metrics(queries, begin, end, scale):
    missing = sum(q.get('query_us') is None for q in queries)
    intervals = clip([[q['at']-q['query_us']*scale,q['at']] for q in queries
                      if q.get('query_us') is not None], begin, end)
    total = None if missing else sum(q['query_us'] for q in queries)
    return intervals, total, missing


# Small synthetic checks for overlapping loans, clipping and missing SQL time.
assert connection_metrics([[-2, 5], [3, 12]], 0, 10, [[2, 4]])[:3] == (10, 12, 8)
assert query_metrics([{'at': 5, 'query_us': None}], 0, 10, 1) == ([], None, 1)
assert query_metrics([{'at': 5, 'query_us': 3}], 0, 10, 1) == ([[2, 5]], 3, 0)
def quantiles(values):
    values=sorted(v for v in values if v is not None)
    return {'n':len(values),**{k:values[max(0,math.ceil(len(values)*p)-1)]/1000 if values else None
        for k,p in [('p50_ms',.5),('p95_ms',.95),('p99_ms',.99)]}}

samples=[]; plans=[]
for run_name in ['d12-timeline-g1-r1','d12-timeline-g0sql-r1']:
    path=RAW/run_name/'timeline.ndjson'
    for raw in path.open():
        data=json.loads(raw)
        scale=data['native_units_per_second']//1_000_000
        events=sorted(data['events'],key=lambda x:x['at'])
        parents={e['child']:e['pid'] for e in events if e['type']=='spawn'}
        marks=collections.defaultdict(dict)
        request_pids={}
        for e in events:
            if e['type']=='mark' and isinstance(e['name'],str) and '/' in e['name']:
                name,request=e['name'].split('/',1)
                marks[request][name]=e['at']
                if name=='request_enter':
                    assert e['pid'] not in request_pids, 'request PID reused in batch'
                    request_pids[e['pid']]=request

        def request_for(pid):
            seen=set()
            while pid and pid not in seen:
                if pid in request_pids:return request_pids[pid]
                seen.add(pid);pid=parents.get(pid)
            return None

        stacks=collections.defaultdict(list); spans=collections.defaultdict(list)
        loans=collections.defaultdict(list); pending_loans=collections.defaultdict(list)
        sqls=collections.defaultdict(list); unmatched=0; unmatched_checkins=collections.Counter()
        for e in events:
            pid=e['pid'];request=request_for(pid)
            if e['type']=='sql' and request:
                sqls[request].append(e)
            elif e['type']=='call':
                stacks[pid].append(e)
                if e['mfa']=='DBConnection.checkin/1':
                    if pending_loans[pid]:
                        acquired=pending_loans[pid].pop()
                        if request:loans[request].append([acquired,e['at']])
                    elif request:
                        unmatched_checkins[request] += 1
            elif e['type']=='return':
                stack=stacks[pid]
                found=next((i for i in range(len(stack)-1,-1,-1) if stack[i]['mfa']==e['mfa']),None)
                if found is None:
                    unmatched+=1;continue
                start=stack[found];del stack[found:]
                if request:spans[request].append({**start,'end':e['at']})
                if e['mfa']=='DBConnection.checkout/3':pending_loans[pid].append(e['at'])

        for request, marker in marks.items():
            if not {'request_enter','request_leave'} <= marker.keys():continue
            begin,end=marker['request_enter'],marker['request_leave']
            def selected(prefix):
                return [[max(begin,s['at']),min(end,s['end'])] for s in spans[request]
                        if any(s['mfa'].startswith(p) for p in prefix) and s['end']>=begin and s['at']<=end]
            intervals={
                'authentication':selected(['GroupherServerWeb.Context.call/']),
                'front_desk':selected(['GroupherServerWeb.Middleware.FrontDesk.call/']),
                'receipt_transaction':selected(['GroupherServer.CMS.Command.Receipt.Runner.execute_receipt_transaction/']),
                'result_build':selected(['InteractionA0.Boundary.present_result/',
                    'InteractionA0.Diagnostics.CommandResult.build/',
                    'GroupherServer.CMS.Interactions.CommandResult.build/']),
            }
            if {'checkout_callback_enter','client_connection_prepared'} <= marker.keys():
                intervals['client_connection_build']=[[marker['checkout_callback_enter'],marker['client_connection_prepared']]]
            if data['outer_checkout']:
                intervals['outer_checkout_region']=[[marker['checkout_requested'],marker['checkout_callback_enter']]]
            # 编码可能嵌套，先合并。同一请求全部Jason编码包含Gate谓词构建，不能称为只做响应序列化。
            json_intervals=selected(['Jason.encode!/','Jason.encode_to_iodata!/'])
            primary=[v for values in intervals.values() for v in values]
            known=length(primary)
            query_native, query_sum, missing = query_metrics(sqls[request], begin, end, scale)
            held, accumulated, residual, clipped_loans = connection_metrics(loans[request], begin, end, query_native)
            outstanding = sum(len(v) for pid,v in pending_loans.items() if request_for(pid)==request)
            loan_complete = bool(clipped_loans) and not outstanding and not unmatched_checkins[request]
            query_covered=length(query_native)
            elapsed=(end-begin)/scale
            samples.append({'source':run_name,'batch':data['label'],'request_id':request,
                'profile':'prebuilt_client' if 'prebuilt_client_connection' in data['label'] else 'regular',
                'group':data['group'],'variant':data['variant'],'outer_checkout':data['outer_checkout'],
                'concurrency':data['concurrency'],'elapsed_us':elapsed,
                'phases_us':{k:length(v)/scale for k,v in intervals.items()},
                'other_and_unattributed_us':max(0,(end-begin-known)/scale),
                'jason_all_encode_union_us':length(json_intervals)/scale,
                'db_connection_wall_union_us':held/scale if loan_complete else None,
                'db_connection_accumulated_us':accumulated/scale if loan_complete else None,
                'occupancy_outside_query_proxy_us':residual/scale if loan_complete and not missing else None,
                'ecto_query_time_wall_proxy_us':query_covered/scale if not missing else None,
                'ecto_query_time_sum_us':query_sum,
                'sql_query_time_missing_count':missing,
                'connection_unmatched_checkins':unmatched_checkins[request],
                'connection_outstanding_checkouts':outstanding,
                'connection_interval_count':len(clipped_loans),
                'connection_intervals_relative_us': [[(a-begin)/scale,(b-begin)/scale] for a,b in clipped_loans],
                'sql_statements':len(sqls[request]),
                'sql_child_processes':len({q['pid'] for q in sqls[request] if q['pid'] not in request_pids}),
                'physical_backend_ids':sorted({q['backend_pid'] for q in sqls[request] if q.get('backend_pid')}),
                'trace_unmatched_returns_in_batch':unmatched,
                'network_queue_us':None,'exact_server_cpu_us':None,
                'phase_intervals_relative_us':{k:[[(a-begin)/scale,(b-begin)/scale] for a,b in union(v)] for k,v in intervals.items()},
                'sql_intervals_relative_us':[[(a-begin)/scale,(b-begin)/scale] for a,b in union(query_native)]})
        plans += [{'source':run_name,'batch':data['label'],**p} for p in data['plans']]
        del data,events,raw

groups=[]
keys=sorted({(s['source'],s['variant'],s['outer_checkout'],s['concurrency'],s['profile']) for s in samples})
for key in keys:
    rows=[s for s in samples if (s['source'],s['variant'],s['outer_checkout'],s['concurrency'],s['profile'])==key]
    metrics={k:quantiles(s[k] for s in rows) for k in ['elapsed_us','other_and_unattributed_us',
        'jason_all_encode_union_us','db_connection_wall_union_us','db_connection_accumulated_us','occupancy_outside_query_proxy_us',
        'ecto_query_time_wall_proxy_us','ecto_query_time_sum_us']}
    phases=sorted({p for s in rows for p in s['phases_us']})
    metrics.update({p:quantiles(s['phases_us'].get(p) for s in rows) for p in phases})
    groups.append({'source':key[0],'variant':key[1],'outer_checkout':key[2],'concurrency':key[3],
        'profile':key[4],'requests':len(rows),'sql_query_time_missing_count':sum(s['sql_query_time_missing_count'] for s in rows),'incomplete_connection_samples':sum(s['db_connection_wall_union_us'] is None for s in rows),'metrics':metrics,'physical_backends_per_request':{k.replace('_ms',''):v for k,v in quantiles([1000*len(s['physical_backend_ids']) for s in rows]).items()}})

result={'status':'detailed_instrumented_request_regions','requests':len(samples),'groups':groups,'samples':samples,
    'limits':['detailed tracing perturbs timing; use independent instrumentation-control experiment',
        'physical DBConnection intervals are observed, SQL coverage is a callback-anchored proxy, residual is not pure CPU',
        'first collector maps missing SQL queue/decode/idle to zero; those fields not aggregated',
        'inclusive child phase distributions cannot be added; primary per-request intervals use union',
        'no real network listener or transport queue measured; no exact per-request server CPU',
        'Jason includes Gate predicate JSON construction, client token and response encoding']}
(DOC/'evidence/request-timeline.json').write_text(json.dumps(result,ensure_ascii=False,indent=2)+'\n')
(DOC/'evidence/sql-plans.json').write_text(json.dumps({'plans':plans,'scope':'after requests; not part of latency'},ensure_ascii=False,indent=2)+'\n')
lines=['# D2 请求时间线及连接占用','','> 状态：已完成既有证据重算','',
       f'详细采样共{len(samples)}个实际请求；正常窗口不启用该追踪。以下各阶段分别取请求分位数，不将阶段p95相加。完整区间、跨进程关系与样本见[evidence/request-timeline.json](evidence/request-timeline.json)。','',
       '## 测量口径','',
       '- 入队只覆盖本地Task与连接阶段，未启动网络监听；真实网络/代理排队为null。',
       '- DBConnection.checkout/3返回至checkin/1调用按 PID 配对并裁剪到请求边界；wall_union 为墙钟并集，accumulated 为逐连接累计（重叠分别计算）。未配对记录使连接指标未知。原追踪未保存 checkout 返回值，无法单独验证失败返回的类型。',
       '- SQL时间来自Ecto query_time，包含执行/传输/等待等；回调锚定区间是近似覆盖，连接持有中未覆盖部分含计算、调度、解码及追踪，不能全部叫CPU。',
       '- 事务、资源定位、认证与结果构造按实际调用区间；并集计算避免嵌套重复。完整JSON编码包含Gate谓词构建，不能当作只做响应序列化。',
       '- 同用户串行及48用户热点批次是详细归因，不等价30秒高并发正常吞吐。预构造客户端连接只移出测试签JWT/用户再读，仍执行真实服务端认证。','',
       f"- SQL query_time 缺失语句数 {sum(s['sql_query_time_missing_count'] for s in samples)}；连接未完整配对样本数 {sum(s['db_connection_wall_union_us'] is None for s in samples)}。缺失时间不计作零。", '', '## 分组阶段分位数','',
       '| 分组 | 并发 | 整请求checkout | 阶段 | 样本 | p50 ms | p95 ms | p99 ms |',
       '| --- | --- | --- | --- | ---: | ---: | ---: | ---: |']
for g in groups:
    for name,q in g['metrics'].items():
        lines.append(f'| {g["source"]}/{g["variant"]}/{g["profile"]} | {g["concurrency"]} | {g["outer_checkout"]} | {name} | {q["n"]} | {q["p50_ms"]} | {q["p95_ms"]} | {q["p99_ms"]} |')
lines+=['','## 未归因及解释边界','',
        '各请求总区间减去已知主阶段并集后，仍保留other_and_unattributed，不将它补成某个猜测的CPU或GraphQL成本。normal窗口的VM CPU/GC属于另一数据源和范围，不与这些阶段直接相加。已采只读执行计划均在请求结束后执行，未混入以上延迟。','',
        '诊断工具干扰、完整语义候选及正常三轮结果见[最终诊断](comparison.md)和[正确性证据](evidence/candidate-correctness-verification.json)。']
(DOC/'D2-request-timeline.md').write_text('\n'.join(lines)+'\n')
print(json.dumps({'requests':len(samples),'groups':len(groups),'plans':len(plans)}))
