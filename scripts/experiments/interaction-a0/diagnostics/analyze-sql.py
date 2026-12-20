#!/usr/bin/env python3
"""从真实串行请求生成逐条SQL账本；事务、夹具与业务分别计数。"""
import collections
import hashlib
import json
from pathlib import Path

MAIN = Path('/Users/xieyiming/.codex/worktrees/interaction-async-a0/groupher')
DOC = MAIN / 'docs/feature/interaction/roadmap/async-reaction-stats-a0/diagnostics'
RAW = MAIN / '.playwright/interaction-a0/diagnostics'

def first(path):
    with path.open() as stream:
        return json.loads(stream.readline())

def classify(query, seq):
    sql = query['sql']; source = query['source']; verb = query['verb']
    if seq == 1 and source == 'users' and verb == 'SELECT':
        return '客户端夹具', '实验开销', 'simu_conn签发测试JWT前再次读取用户；真实服务端不需要这条签发查询'
    if verb in ['BEGIN','COMMIT','ROLLBACK','SAVEPOINT','RELEASE']:
        return '事务控制', '必须保留', '协议控制语句；不等同业务查询'
    if 'set_config(' in sql:
        return '事务配置', '必须保留', '现行锁/语句超时；不以删除保护换SQL数量'
    if source == 'command_receipts':
        return 'Receipt', '必须保留', '认领/去重/确认/恢复；零行INSERT仍是实际执行的语句'
    if source == 'log_events':
        return '命令日志', '保留，移出事务待验证', '当前在Receipt事务内；不能直接删除或丢失可靠审计'
    if source == 'article_upvotes':
        if verb in ['INSERT','DELETE']:
            return 'Gate与Fact', '必须保留', '条件变更与唯一键；包括绑定KEY SHARE、外键及Fact冲突'
        return '私人Fact读回', '可合并', '不能用命令时outcome代替当前状态；D已合入私人快照'
    if source == 'users':
        if verb == 'UPDATE':
            return '身份活动', '可延后待验证，现保留', '首个新账号请求的活动元数据更新；后续请求可能不执行'
        return '身份/资料', '按来源区分', 'Context fresh_user必须保留；默认详情的作者资料读取不属本写入口所需'
    if source in ['article_publics','authors','article_asset_refs','community_tags',
                  'article_snapshot_posts','article_lifecycles','pinned_articles','post_states',
                  'community_lifecycles','community_dashboards']:
        return '默认详情关联', '可消除或合并', 'identity仍保留资源可见性/完整性判断，省去详情字段及额外关联加载'
    if source == 'articles':
        return '资源定位', '必须保留身份，详情可消除', 'identity携带ID/thread/请求社区/innerId；不是跳过Gate'
    if source == 'communities':
        return '社区定位', '首次保留，重复可合并', 'SQL版把提交后的Binding/Community/Stats融合，不能盲目复用过期授权'
    if source == 'article_bindings':
        return '结果定位/快照', '可合并', 'G0-sql融合查询也以该表作为source；以完整SQL而非source名判断读取范围'
    if source == 'article_stats':
        return '公开或私人快照', '按合同保留/可合并', '旧默认详情有预读，提交后仍需结果；完整选集与最小选集分开'
    if source in ['post_reaction_infos','post_emotion_infos']:
        if verb in ['INSERT','UPDATE']:
            return '同步公开投影', 'G1有意移除', '原G0-sql真实业务仍执行；不是前序优化遗漏'
        return '旧私人完整投影', '可合并和按字段精简', '包含预览/待办等未选中字段，SQL版command_state保留必要私有字段'
    if source in ['analysis_metric_events','outbox_events']:
        return '真实业务副作用', 'G1有意移除', '不将缺少可靠事件/全部消费者的G1称为可发布业务'
    return '待逐项核对', '待验证', '依据完整SQL及调用栈，缺证据不补零'

cases = [('G1-original', first(RAW/'d12-sql-audit-g1-r1/requests.ndjson')),
         ('G0-sql', first(RAW/'d12-sql-audit-g0sql-r1/requests.ndjson')),
         ('G1-fact-fused', first(RAW/'d12-sql-audit-fused-r2/requests.ndjson'))]
ledgers=[]
for name, sample in cases:
    queries = sorted([e for e in sample['events'] if e['type']=='sql' and e['scope']=='request'],key=lambda e:e['at'])
    in_tx=False; entries=[]
    for seq, q in enumerate(queries,1):
        phase, category, reason=classify(q,seq)
        if q['verb']=='BEGIN': in_tx=True
        frames=q.get('stack',[])
        caller=next((x for x in frames if not x['mfa'].startswith(('GroupherServer.Repo.',))),None)
        entries.append({**q,'sequence':seq,'transaction_scope':'receipt_transaction' if in_tx else 'outside_explicit_receipt_transaction',
            'phase':phase,'category':category,'reason':reason,'caller':caller,'measured_lock_hold_us':None,
            'queue_us':None if q.get('queue_us')==0 else q.get('queue_us'),
            'decode_us':None if q.get('decode_us')==0 else q.get('decode_us'),
            'legacy_zero_scope':'early collector collapses missing queue/decode/idle to zero; zero not asserted as measured'})
        if q['verb'] in ['COMMIT','ROLLBACK']:in_tx=False
    controls=sum(x['phase'] in ['事务控制','事务配置'] for x in entries)
    fixture=sum(x['phase']=='客户端夹具' for x in entries)
    ledgers.append({'path':name,'request_label':sample['label'],'statement_count':len(entries),
        'control_and_configuration':controls,'client_fixture':fixture,'business':len(entries)-controls-fixture,
        'verb_counts':dict(collections.Counter(x['verb'] for x in entries)),'entries':entries})

output={'status':'real_serial_request_sql_ledger','scope':'首次新用户有效点赞、既有空投影/参与映射、原完整选集；不是所有生产身份/数据形态的固定SQL数',
        'queue_decode_note':'early raw zeros may represent unavailable values; preserved raw unchanged; current collector v2 uses null',
        'ledgers':ledgers}
(DOC/'evidence/sql-ledger.json').write_text(json.dumps(output,ensure_ascii=False,indent=2)+'\n')
lines=['# D2 逐条SQL与同步工作审计','','> 状态：in-progress','',
       '约34条的原始成本凭证属于G4，含可靠事件INSERT及published_stats读取。G1首次有效点赞实测32条；它不是32条业务查询。以下语句按真实执行顺序列出，完整规范化SQL和源码栈见[evidence/sql-ledger.json](evidence/sql-ledger.json)。', '',
       '| 路径 | 全部语句 | 业务语句 | BEGIN/COMMIT及超时配置 | 客户端夹具 |',
       '| --- | ---: | ---: | ---: | ---: |']
for ledger in ledgers:
    lines.append(f'| {ledger["path"]} | {ledger["statement_count"]} | {ledger["business"]} | {ledger["control_and_configuration"]} | {ledger["client_fixture"]} |')
lines+=['','这些数字限定于本次Bearer身份、完整选集和夹具。浏览器Session、非空资料刷新、首建/无变化/重放等分支会改变数量；后续同用户通常不再执行首次活动更新。一次Ecto语句不是一次有效变化，ON CONFLICT零行仍计语句。事务外表示不在Receipt显式事务内，PostgreSQL每条语句仍有隐式事务。','',
        '## 单变量语句差异','',
        '| 路径 | 首次有效点赞语句数 | 唯一增量 |',
        '| --- | ---: | --- |',
        '| 原G1 | 32 | 默认详情 + 旧结果组装 |',
        '| identity | 19 | 只切换已有identity视图，减少13条不必要的详情/关联读取 |',
        '| stats | 17 | 公共Binding/Community/Stats融合，减少2条 |',
        '| combined / C | 16 | 私人command_state去掉无关预览读取，减少1条 |',
        '| fact_fused / D | 15 | 当前Fact exists并入私人快照，减少1条；逻辑存在检查仍执行 |','',
        '不能把全部减少都归功一条SQL，更不能直接按数量换算吞吐。C/D没有可靠事件和完整消费者；G0-sql已经具有上述前序优化，B→D不是对已优化生产版本的新收益。','']
for ledger in ledgers:
    lines += [f'## {ledger["path"]}：真实首写顺序','',
              '| 序号 | 阶段 | 调用位置 | SQL/表 | 次数 | 控制事务内 | query µs | 类别 | 用途与建议 |',
              '| --- | --- | --- | --- | ---: | --- | ---: | --- | --- |']
    for x in ledger['entries']:
        caller = x['caller']
        location = (caller['mfa']+' '+caller['file']+':'+str(caller['line'])) if caller else '见完整栈'
        lines.append(f'| {x["sequence"]} | {x["phase"]} | {location} | {x["verb"]} {x["source"] or "控制/配置"} | 1 | {x["transaction_scope"]=="receipt_transaction"} | {x["query_us"]} | {x["category"]} | {x["reason"]} |')
lines+=['','## 时间及取证边界','',
        'query µs为该次Ecto query_time，含驱动/传输/等待等，不是纯数据库CPU或精确锁等待。逐条首写样本用于归因；不能拿其单次耗时排名，也不能把SQL时间或阶段p95直接相加。早期采集器把缺失queue/decode/idle映成0，本账本不把这些零解释成实测零；新采集器保留null。','',
        '所有后续优化判断需同时查看[事务与锁](D2-transaction-and-locks.md)、[请求时间线](D2-request-timeline.md)和[新增配对](comparison.md)。完整SQL指纹、调用栈与计划保留在原始详细样本，不保存查询参数或凭据。']
(DOC/'D2-sql-audit.md').write_text('\n'.join(lines)+'\n')
print([(x['path'],x['statement_count'],x['business']) for x in ledgers])
