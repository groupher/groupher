# P0 路径及事务合同

S 通过原产品 Schema；A 通过隔离实验 schema 调用原 Authorize、FrontDesk identity、Gate、CommandPipeline、Receipt、Persist 和命令日志。两个执行器使用相同 GraphQL Execute、相同真实用户 Bearer 验证、相同 UpvotePost 和 UndoUpvotePost 完整选集。

## 实测独立 SQL 样本

采样包含测试器构造认证的查询、真实请求 SQL 与事务控制语句；逐请求归因采样不进入正式窗口。

| 场景 | S SQL | A SQL |
|---|---:|---:|
| 首次有效点赞 | 19 | 16 |
| 稳定有效点赞 | 18 | 15 |
| 有效撤赞 | 18 | 15 |
| 相同命令重放 | 12 | 12 |

| 节点 | S | A | 事务位置 / 共享统计写锁 |
|---|---|---|---|
| 身份认证 | users | users | 前置，无 |
| 资源定位 | communities + articles | communities + articles 轻量 identity | 前置，无 |
| Gate | 准入嵌入 Fact 条件 | 准入嵌入 Fact 条件 | 事务内，无共享统计写锁 |
| Receipt | claim + confirm | claim + confirm | 事务内，按命令身份 |
| Fact | ArticleUpvote INSERT 或 DELETE | 同左 | 事务内，按用户和目标 |
| 可靠事件 | outbox_events | a0_boundary_events | 事务内 |
| 同步统计 | post_reaction_infos INSERT/UPDATE | 无 | S 持共享统计行写锁，A 无 |
| Analysis | analysis_metric_events INSERT | 无 | S 前台事务内 |
| 命令日志 | log_events INSERT | 同左 | 事务内 |
| 公共统计读取 | 组合 article_bindings 查询 | 同类组合查询融合 publication fence 与 stats | 提交后，只读 |
| 私人状态 | article_stats 查询 | 同类查询融合当前 ArticleUpvote EXISTS | 提交后，只读 |

A 在同一有效变化中先写 Fact，再写可靠事件、确认 Receipt，最后写命令日志并提交。回滚采样实际出现 ArticleUpvote INSERT 和 a0_boundary_events INSERT，随后 ROLLBACK，定向断言无残留 Fact、Receipt 或孤立事件。A 首次互动未发布时公开 count/revision 为零，非零 publication fence 对应的 Stats 遗失时返回既有 command_result_unavailable 错误。公开统计与私人 Fact 查询各一次。

历史 G4 Dispatcher 实际领取来源，逐事件待办供 Stats 批量处理，Preview 按目标独立提交。发布凭证、Bitmap、Count、版本和任务确认使用原隔离实验实现。投入正式压力前的小样本已验证实际 Worker 和自动追平。

## 证据

原始样本位于两 checkout 的 .playwright/interaction-a0/core-architecture/core-p0-{a,s}-contract-20261220-02/contract.ndjson。源文件和 GraphQL 选集完整哈希在正式冻结合同中记录。
