# P3 同源事件联合消费

> 状态：historical


## 结论

三组功能用例全部通过。同一份真实提交的 Post 点赞、撤赞事件可以独立支撑当前状态的合并发布和逐动作历史统计。Analysis 交接回滚时，Stats 和 Preview 仍能完成发布，解除故障后无需新增互动请求即可通过独立扫描、消费及 checkpoint 追平。恢复操作由测试显式触发。

## 实际链路

完整 Plug GraphQL 入口沿用 P1 A 的 fact_fused 变体。原 Authorize、Gate、CommandReceipt、Fact、同事务可靠事件写入与结果读取保持一致。测试使用真实互动请求及原有数据库消费函数。

- 原 G4 Dispatcher 读取 a0_boundary_events，生成 Stats 待办及 Preview 目标进度。
- Stats 原子发布 Bitmap、Count 并确认待办，Preview 独立排序及确认。
- AnalysisSource 按同一 event_id 及真实 UTC 小时从源事件扫描、事务入账，Analysis.consume 聚合并 checkpoint。源事件派发标记不充当 Analysis 完成确认。

参考旧版 04c-analysis.md 记录的独立 Analysis 协议，本轮新增的是与优化 GraphQL、Stats、Preview 同源组合的证据。没有新增 Analysis Dispatcher 订阅，也未验证自动调度或联合性能。

## 三组结果

| 用例 | 有效命令 / 唯一事件 | Analysis adds / removes / net | 最终 Count | Stats / Preview 发布 | 结果 |
|---|---:|---|---:|---|---|
| 同用户加撤加撤 | 4 / 4 | 2 / 2 / 0 | 0 | 1 / 1 | 通过 |
| 多用户交错 | 4 / 4 | 3 / 1 / 2 | 2 | 1 / 1 | 通过 |
| Analysis 交接回滚 | 3 / 3 | 2 / 1 / 1 | 1 | 1 / 1 | 通过 |

每个命令均核对持久化 Receipt 的目标、outcome、返回当前私人状态与真实 Fact。交错用例额外执行旧命令重放和无变化请求，原确认保持，当前私人状态按 Fact 读取，可靠事件及历史入账无增加。

所有 Stats 精确成员与 Fact 一致，Count 与成员集合大小一致，Preview 最近成员集合及顺序通过。所有逐事件 ledger 的身份、UTC 小时、delta、consumed 状态，以及实际每小时 adds/removes/net 按事件桶对账。

| 消费者 | 成功 | 待办 | 重试及去重 | 漏记 |
|---|---|---|---|---:|
| Dispatcher | 11 个来源派发 | 0 | 逐组再次派发返回 0 | 0 |
| Stats | 3 次合并发布 | 0 | 再次执行无新发布 | 0 |
| Preview | 3 次发布 | 0 | 再次执行无新发布 | 0 |
| Analysis | 11 个事件入账且已消费 | 0 | 1 次受控交接回滚后人工重试，各组重复交接和消费均返回 0 | 0 |

故障组在 Analysis 交接回滚后，源待办为 3，Analysis ledger 为空并返回 partial，Stats/Preview 发布完成且待办为 0。人工再次调用交接、聚合、checkpoint 完成后，Analysis 读回 complete、net=1，原 Stats/Preview 快照和发布次数保持一致。没有任何额外互动请求或直接改写消费结果。

## 证据与复现

- [净零四动作](evidence/net-zero.json)
- [多用户交错](evidence/interleaved.json)
- [故障后恢复前](evidence/isolated-recovery-before.json)
- [恢复完成](evidence/isolated-recovery.json)
- [实测日志](evidence/runner.log)
- [版本及文件哈希](evidence/manifest.json)

原 A0 checkout 的实验 test 数据库归属核对通过，复用已安装依赖和原隔离实验迁移。首轮 3/3 通过，第二轮补充持久化 Receipt 和失败阶段的证据断言，3/3 通过，耗时 14.3 秒。两轮原始证据分别保存在 .playwright/interaction-a0/p3-joint-20261220-01 和 -02，首轮记录保留。

在 A0 checkout 的 backend/api 目录执行下列命令，A0_P3_REPORT 应使用新建的独立证据目录，SCENARIO_GRAPHQL_DIR 指向该 checkout 的既有 GraphQL 文档目录。

    MIX_ENV=test TEST_REF_ISOLATED=1 A0_P3_JOINT=1 SCENARIO_GRAPHQL_DIR=/path/to/graphql A0_P3_REPORT=/path/to/new-report mix test test/performance/interaction_a0/p3_joint/joint_test.exs --include performance

实际执行的是功能验证，无新增正式性能窗口。没有验证 Analysis 自动调度、跨消费者共享 Dispatcher 订阅、长期稳态容量、发布可见延迟及其他领域消费者。P3 证据仅覆盖 Post 点赞、撤赞，不批准 A1。
