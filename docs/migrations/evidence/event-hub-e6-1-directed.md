# E6.1 定向交接与恢复

基线 0f081dc761caa9e7809af3d2e038a6350733d8db，独立受管 secondary cb917718ca377113，PostgreSQL 14.23。test 库 916 个迁移版本，指纹 725046a4f4d5646f91edb8f2d3a36fd6。使用既有 cms.public_cache_invalidations、原唯一索引与 PublicCachePurge，未新增表或队列。隔离声明模拟来源，真实 PublicCache 和 Oban 在事务内执行，Req.Test 代替外部网络。当前生产静态声明、定时任务和 CMS 写入口未启用此候选。

## 事务和故障证据

[测试](../../../backend/api/test/groupher_server/public_cache/directed_test.exs)使用 EventHub :handoff 监听器，每项确认前在同一事务复核原失效行和未终结的 PublicCachePurge 任务。来源 event_id、类型、聚合类型和聚合 ID 共同防重。冻结社区、配置 zone 与规范标签。重提必须一致。仅返回 completed 而无意图时拒绝确认。Oban 未启动时回滚失效行，工作延期。

进程在登记意图和任务后、事务提交前退出，外部连接核实没有已提交的失效行，工作仍处于已领取。模拟租约到期后重领，第 2 代完成。提交后终止进程，删除本次模拟丢失的唤醒，通过 PublicCache.sweep_directed(nil) 重建一个任务，重复补扫不重复登记。任务执行一次完成，原 WorkItem 无新领取。补扫只处理有冻结 zone 的到期失效行，按 ID 游标每页最多 25 条，允许下次从头复查。实际接入前还须安排定时补扫及独立失败恢复。

超时后保留原尝试标识、范围和 external_unknown 诊断，状态为 dead。重放 Job 和补扫都不再调用供应商。已领取但未确认的过期尝试同样冻结。429 冷却中拒绝提前发送。区域替换拒绝向新域发送。持久行保留为防重凭据，不允许按普通完成清除。未证明外部受理、幂等保障期限、冻结后对账或最终边缘清除。

## 访问与耗时

从 backend/api 执行：

```sh
mix test test/groupher_server/event_hub_{batch,work,persist,retention,queue,recovery,protection}_test.exs test/groupher_server/event_hub_test.exs test/groupher_server/public_cache_test.exs test/groupher_server/public_cache/{cloudflare_rate_limit,directed}_test.exs --seed 364212
mix test test/groupher_server/cms/assets/provider_failure_test.exs test/groupher_server/cms/press/invalidation_test.exs test/groupher_server/cms/review_recovery_test.exs --seed 690247
```

前组 102 项通过，16.2 秒；后组 25 项通过，3.8 秒。试验后失效行、事件、工作、进度、审计、退役凭据及 Oban 任务均为零。另在独立 Sandbox 用 SqlCapture 采样。首次脚本遗漏 Req 应用初始化，补齐后重测。全部窗口 collected，未归属为 0，业务 SQL 排除事务控制。每个窗口单样本，含首次准备开销。

| 窗口                                 | 业务 SQL |    μs |
| ------------------------------------ | -------: | ----: |
| 逐项领取、意图及任务登记、复核与确认 |       12 | 40071 |
| 同键重登                             |        4 |  1983 |
| 在途补扫                             |        2 |  1148 |
| 补缺唤醒                             |        5 |  1666 |
| 超时冻结                             |        4 | 26706 |
| 冻结后任务重放                       |        1 |   523 |
| 冻结后补扫                           |        1 |   615 |

## 分领域放行边界

- CDN 已核对社区失效、相同目标重提、区域变更、丢唤醒及未知冻结。文章、评论、旧域改名、分批标签、长期对账和重投权限仍需各来源验证。独立手动补扫未挂生产 Cron。
- Asset 现役测试核对拒绝分类、当前对象身份、自动修复的拒绝边界及缺失配置。需补旧对象复用、过期上传、已入队但响应丢失、对账和外部幂等窗口。
- Press 现役测试核对配置与原操作关联、端点拒绝和文章派生。需核销旧 slug、部署目标、命令补登身份及供应商受理未知。
- Review 现役测试核对当前请求、完成回执、过期和替代保护及原操作关联。需补系统与社区层独立尝试、已受理未知、输入过期和迟到结果检查。
- Email 已有站内依据，尚无本批可接管的邮件发送及供应商对账入口。待 MSG5 核对包冻结、原授权、撤权、回调和受理结果。五类均保留[逐目标前置条件](../event-hub-e0-b.md)。
