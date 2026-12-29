#!/usr/bin/env python3
"""给已取证文字候选逐文件归属；不将文字索引冒充完整调用图或实测锁证据。"""
import hashlib
import json
from pathlib import Path
from collections import Counter

root = Path(__file__).resolve().parents[3]
evidence = root / 'docs/feature/interaction/roadmap/async-reaction-stats-a0/evidence'
inputs = ['entry-field-references.json', 'entry-physical-table-references.json',
          'entry-physical-table-references-v2.json', 'entry-query-shared-references.json']
matches = {}
for name in inputs:
    for row in json.loads((evidence / name).read_text())['rows']:
        matches.setdefault(row['path'], []).append({'index': name, 'line': row['line'], 'text': row['text']})


def group(path):
    if '/test/' in path or '.test.' in path or '/tests/' in path:
        return '测试与夹具，不是另一个线上入口'
    if '/priv/repo/migrations/' in path:
        return '历史DDL及约束；现行级联以最终catalog为准'
    if path.startswith('backend/api/sdk/'):
        return 'SDK GraphQL输出选集；公开与私人版本/Schema生成消费者，A5'
    if path.startswith('frontend/'):
        if '/query/' in path:
            return '前端查询/命令/Receipt/缓存；A5公共与私人模型合并'
        if '/hooks/' in path or '/stores/' in path:
            return '前端状态合成与账号隔离；A5'
        if '/spec/' in path or '/schemas/' in path:
            return '前端DTO与运行时校验合同；A5'
        if '/unit/' in path:
            return 'UI展示/排序/操作入口委托；字段消费者，数据库由后端owner负责'
    if '/model/' in path or path.endswith('/model/constraints.ex'):
        return 'Schema/投影字段及唯一约束；实际写入由领域入口负责'
    mapping = [
        ('/cms/article_stats.ex', '公开Stats聚合DTO、Search计数及修复入口；模型版本分别保留'),
        ('/cms/interactions/persist.ex', 'Fact及收藏夹关系持久化；调用方事务'),
        ('/cms/interactions/reactions/', '互动领域命令；Gate/Fact/同步投影/副作用'),
        ('/cms/interactions/projection/sync.ex', '同步公开投影及修复写入口'),
        ('/cms/interactions/projection/query.ex', '私人及公共互动读取；A5本人状态改Fact'),
        ('/cms/interactions/member_previews/', '成员Preview投影与资料刷新'),
        ('/cms/interactions/default_viewer_state.ex', '匿名私人状态DTO，不是已发布公共计数缺行兜底'),
        ('/cms/interactions/scope.ex', '互动事实及投影目标映射'),
        ('/cms/articles/', '公共Article列表/排序/分页；删除与Binding由已登记聚合负责'),
        ('/cms/comments/schema_generation.ex', '结构指纹及构建校验，不是Fact writer'),
        ('/cms/comments/', 'Comment本人状态、作者关系及DTO读取'),
        ('/cms/insights/', '当前可见Fact去重汇总，不能直接改成延迟Bitmap'),
        ('/cms/search_artiments/', '外部Search指标、序列化与投影；A6.3顺序保护'),
        ('/cms/tickets/', 'Ticket来源指标及参与人数读取/汇总；A6.4'),
        ('/cms/seeds/', 'Seed及维护入口；全社区删除含Lifecycle与FK级联'),
        ('/analysis/', '历史Analysis事件、小时快照及参与关系；A6.1/A6.2'),
        ('/accounts/achievements/', '账户成就聚合，用户级串行锁；A6.4'),
        ('/accounts/upvotes.ex', '本人点赞Fact与当前可见Binding分页'),
        ('/groupher_server_web/schema/', 'GraphQL输出/输入合同；resolver委托领域入口'),
        ('/groupher_server_web/middleware/achievement_proof.ex', '私人账户成就读取中间件'),
        ('/lib/helper/', '类型/原子映射工具；不自有互动事务'),
    ]
    if path.endswith('/groupher_server/cms.ex'):
        return 'CMS公共Facade，具体owner见领域入口表'
    for fragment, owner in mapping:
        if fragment in path:
            return owner
    return None


rows = []
for path, locations in sorted(matches.items()):
    owner = group(path)
    if owner is None:
        raise SystemExit('未归类候选：' + path)
    rows.append({'path': path, 'sha256': hashlib.sha256((root / path).read_bytes()).hexdigest(),
                 'owner': owner, 'evidence': 'source classification; runtime metrics only where linked by entry inventory',
                 'measured_lock_hold_us': None, 'references': locations})
result = {'status': 'literal_candidate_files_classified', 'base_sha': '27025a9753034cdaa73a4b31097c2248b8844998',
          'files': len(rows), 'groups': dict(Counter(row['owner'] for row in rows)), 'rows': rows,
          'scope': '原始字段/物理表索引，加实际模型元数据扩展和SDK/共享宏补充的文件并集逐项归属；不等于全仓库调用图闭合。间接Job、Command、Maintenance、删除与消费者订阅的真实链路另见02-entry-inventory及entry-review证据；没有实测的锁时长保留null。'}
(evidence / 'entry-candidate-classification.json').write_text(json.dumps(result, ensure_ascii=False, indent=2) + '\n')
print(json.dumps({'files': len(rows), 'groups': result['groups']}, ensure_ascii=False, indent=2))
