# S1 — Interaction 前台 SQL 优化

状态：施工中。基准为 `f5d4d2ba1d98637e1199c1349cfef58de2cf87d0`，原 SQL 专项为 `b5735d348`，共同基准为 `27025a975`。范围为普通 Post 点赞、撤赞、重放与恢复。

## 历史成果复用审计

| 原优化项                     | 原提交                                                                       | 当前状态                                                                  | 复用决策              | 实施结果                             |
| ---------------------------- | ---------------------------------------------------------------------------- | ------------------------------------------------------------------------- | --------------------- | ------------------------------------ |
| SQL 原生采样与恢复矩阵       | `0f6dc4736`、`1568fb421`                                                     | Scenario 与请求窗口已继承，缺少顺序及可选归因                             | 已继承 / 需要适配     | 复用真实选集、补充顺序与可选归因     |
| 轻量身份                     | `9b4e09299`                                                                  | Post mutation 仍使用详情视图，identity 已存在                             | 可直接复用            | 已复用 Post 入口                     |
| Binding / Community / Stats  | `371733709`                                                                  | 已改用 ReactionStats 与 PublicationFence，仍分别检索 Binding 和 Community | 需要适配              | 已适配同快照读回                     |
| 迁移路径缓存协调             | `ffb3f500c`、`ba5c5b611`、`48c20936e`                                        | 当前异步前端版本合同独立                                                  | 后续 S3               | 本轮保留完整服务端合同               |
| 私人状态快照                 | `aaef1e569`                                                                  | AsyncRead 每维度读取 Fact、发布统计及预览                                 | 需要适配              | 已适配 Fact 与发布维度               |
| 同步统计及旧 Bitmap 权威     | `aaef1e569`、`bed90a89f`                                                     | Fact、可靠事件和异步发布已上线                                            | 已被替代              | 采用当前 Fact 与发布版本             |
| 返回合同                     | `5b4a16d52`                                                                  | 完整 GraphQL 合同仍有效                                                   | 已继承                | 保留                                 |
| 文章收藏、表情；Doc、Comment | `bed90a89f`、`156d38680`、`783ff0bbe`                                        | 新异步消费者及共享读路径                                                  | 后续 S3               | 推广及密集 Comment 验证留待 S3       |
| 点击验收及预算               | `5386e69aa`、`afe5abb10`、`d3723d4b6`、`b9d26ba6c`                           | 当前已有 Scenario Registry 和原生选集                                     | 后续 S4/S5            | 本轮复用原生测试                     |
| 负载与归因修正               | `e48c26dcf`、`963556789`、`03fb2b744`、`d3d3fc14e`、`b5735d348`、`8d63ab7fa` | A8 已有真实双池负载与后台追平测试                                         | 需要适配 / 后续 S4/S5 | 保留采样窗口、有效变更与后台成本边界 |

## 原生 GraphQL 基线

`pnpm scenario:run post.upvote post.undo-upvote --check sql`，4/4 通过（ExUnit 6.1s）。使用本 checkout 的独立 test 库、20 连接、SQL Sandbox、真实前端选集。后台派发、Stats、Preview 在测量后读回阶段执行。原始样本及选集见 [原始样本](interaction-s1-evidence/baseline-core.json)，历史数字存在架构和采样边界差异。

| 场景 | 原始 dev | 原 SQL 分支 | A8 | S1 基线 | S1 最终 | 差值 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 首次点赞 | 34 | 18 | 30 | 30 | 13 | -17 |
| 撤赞 | 31 | 15 | 31 | 31 | 13 | -18 |
| 点赞重放 | 25 | 9 | 26 | 26 | 9 | -17 |
| 撤赞重放 | 25 | 9 | 27 | 27 | 9 | -18 |

首赞 SQL 由事务前 16、事务内 8、事务后 6 条组成；撤赞的提交后多一次成员资料读取。重放仍执行事务前完整详情读取，事务内认领冲突、读回 Receipt、写审计日志，随后组装现时路径及状态。SQL 总数包含事务配置 SELECT，BEGIN/COMMIT 独立计量。

## 施工批次

| 批次 | 改动                                      | 首赞 | 撤赞 | 点赞重放 | 撤赞重放 |
| ---- | ----------------------------------------- | ---: | ---: | -------: | -------: |
| S1.0 | 基线                                      |   30 |   31 |       26 |       27 |
| S1.1 | 轻量身份                                  |   17 |   18 |       13 |       14 |
| S1.2 | 复用现有事务内条件准入                    |   17 |   18 |       13 |       14 |
| S1.3 | 当前 Binding、Community 与公共 Stats 合并 |   15 |   16 |       11 |       12 |
| S1.4 | 单快照 Fact 与已发布私人状态              |   13 |   13 |        9 |        9 |
| S1.5 | 保留回执认领、恢复及审计                  |   13 |   13 |        9 |        9 |

补充原生基线采用相同选集与挂载点，`SCENARIO_SQL_ATTRIBUTION=1` 采集顺序、调用模块、脱敏 SQL、耗时及结果规模，8/8 通过（6.3s）。稳定点赞 30、重复点赞 31、重复撤赞 30、交错重放 26。详见[扩展基线](interaction-s1-evidence/baseline-attribution.json)。详细归因下的耗时仅用于诊断。

完整扩展基线 10/10（5.6s）。含标签、附件、正文及评论参与者的 Post 首赞 30 条；提交后结果缺失、恢复公共行后的同 ID 重放 26 条。Fact、Receipt、InteractionEvent 在测量外独立核对。[富夹具及恢复基线](interaction-s1-evidence/baseline-recovery-rich.json)。

并发基线使用 A8 的独立 dev 库双池（前台 12、后台 2），64 篇 Post、24 位操作者，热点及分散两种模式各取 4/12 lanes、5 秒一轮。为控制 S1 定向采样时间，将持续窗口缩短为 5 秒、1 轮。交错增撤以 `CHANGED` 计有效吞吐。4 窗口共 2545 有效变更，0 请求错误、0 读回错误、0 对账差异，最终追平。[原始负载结果](interaction-s1-evidence/baseline-load.json)。负载采用 A8 固定精简选集，与原生 SQL 详细归因的完整选集分别比较。

运行命令（在 `backend/api`）：`INTERACTION_A8=1 INTERACTION_A8_SECONDS=5 INTERACTION_A8_PAIRS=1 INTERACTION_A8_CONCURRENCY=4,12 INTERACTION_A8_REPORT=/tmp/s1-load-baseline.json MIX_ENV=test mix test test/performance/interaction_a8/runtime_load_test.exs --include performance --seed 0`。

S1.1 复用 `9b4e09299` 的 Post mutation identity view，10/10（6.0s）。事务前保留认证用户、社区、带 scope 的 Article identity 三条查询，作者身份参数目前无其他消费者。事务内仍由 `Gate.post_upvote_query/2` 的用户活跃锁和带 Lifecycle/Binding 的条件 Fact 写入负责权威准入。S1.2 审计确认 A8 已完成 Fact 条件写入和事件来源查询合并，事务内读取有独立资格、锁及事件归属职责，提交后定位继续在 S1.3/S1.4 优化。[阶段结果](interaction-s1-evidence/s1-1.json)。

S1.3 适配 `371733709`，在同一查询读取当前 Binding、Community 和异步已发布 Stats，保留缺失投影、修复 Fence、解绑错误及 cached-only 用户快照。10/10 场景通过（7.1s），每次减少 2 条读取；CommandResult 测试 4 项通过（2.7s），另 1 项 A8 runtime 默认跳过。新增解绑、重新绑定及社区重命名验证。[阶段结果](interaction-s1-evidence/s1-3.json)。

S1.4 由 Post upvote/undo 的 CommandResult 选择即时 Fact 加已发布 Stats 的单快照查询，一次读取固定关系和表情维度的独立版本，省去三次按维度查询及成员资料加载。初轮 10/10 场景通过（7.8s），最终 tagged tuple 版本与投影、结果回归合计 27/27（10.3s）；稳定点赞、重复点赞、重复撤赞、富夹具均 13，交错重放及恢复均 9。完整[最终归因](interaction-s1-evidence/final-attribution.json)保留了两条提交后查询和各自 SQL。S1.5 已验证重放只走认领冲突、恢复、日志和现时读回，首次执行专有 Fact、Event、Gate 内部锁均没有重跑。保留 INSERT 冲突处理以维持同 ID 并发认领及固定锁顺序；回执数据合同无需修改。

## 分阶段成本

| 阶段                   | 首赞前 / 后 | 撤赞前 / 后 | 赞重放前 / 后 | 撤重放前 / 后 | 剩余职责                           |
| ---------------------- | ----------: | ----------: | ------------: | ------------: | ---------------------------------- |
| Authentication         |       1 / 1 |       1 / 1 |         1 / 1 |         1 / 1 | 当前身份                           |
| FrontDesk / Gate Scope |      15 / 2 |      15 / 2 |        15 / 2 |        15 / 2 | 请求社区及可见 Article identity    |
| Receipt / 事务配置     |       4 / 4 |       4 / 4 |         3 / 3 |         3 / 3 | 超时、认领、确认 / 恢复            |
| Gate / 当前身份锁      |       1 / 1 |       1 / 1 |         0 / 0 |         0 / 0 | 活跃操作者与条件 Fact 的事务内准入 |
| Fact                   |       1 / 1 |       1 / 1 |         0 / 0 |         0 / 0 | 条件 INSERT/DELETE                 |
| InteractionEvent       |       1 / 1 |       1 / 1 |         0 / 0 |         0 / 0 | 当前 Binding、作者及可靠变更来源   |
| 审计                   |       1 / 1 |       1 / 1 |         1 / 1 |         1 / 1 | 命令日志                           |
| CommandResult 公开状态 |       3 / 1 |       3 / 1 |         3 / 1 |         3 / 1 | 当前定位和已发布 Stats             |
| CommandResult 私人状态 |       3 / 1 |       4 / 1 |         3 / 1 |         4 / 1 | 本人 Fact、已发布关系和版本        |
| 合计                   |     30 / 13 |     31 / 13 |        26 / 9 |        27 / 9 | BEGIN/COMMIT 另计 2 条控制语句     |

S1.2 已保留事务内复查、条件写入以及可靠事件的必要成本。原 SQL 专项为同步投影，A8 为异步 Fact + InteractionEvent，跨历史阶段不可直接计算正式收益。

定向回归：Interaction、Receipt、Gate、Community Lifecycle 共 185 通过、22 默认跳过（69.8s），Post/Blog/Changelog/Doc 的 GraphQL 点赞与用户读回 25/25（10.1s）。完整归因测试校验 Fact、Receipt、Event 数量以及详情、路径重复定位、成员预览的 SQL 来源。
