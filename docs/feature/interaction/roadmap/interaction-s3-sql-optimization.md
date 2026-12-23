# Interaction S3 前台 SQL 优化

施工从 S2 合并后的 `e8d375fb03a5929ff3dbd486542618bd6b483332` 起步。该版本与跨项目 B0 计划的固定版本一致。B1 只测 GraphQL 前台请求和事务成本，保留自动订阅、Search、EventHub 之外的现有消费者和可靠事件合同。

## S3.0 入口与基线

实际 GraphQL 入口包含 Post、Blog、Changelog、Doc 的点赞、撤赞、表情添加、取消，以及 Account 的通用收藏、取消收藏。Comment 有点赞、撤赞、表情添加、取消。Ticket 通过其反馈来源承接相关互动，公开 Schema 没有独立的 `upvoteTicket` 或 `emotionToTicket`。

| 实际资源                   | GraphQL Operation                                                                | Resolver 与 owner                                                                                    |
| -------------------------- | -------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------- |
| Post、Blog、Changelog、Doc | `Upvote{Thread}`、`UndoUpvote{Thread}`                                           | `Resolvers.CMS.Interactions` → `Reactions.Upvote`                                                    |
| Post、Blog、Changelog、Doc | `EmotionTo{Thread}`、`UndoEmotionTo{Thread}`                                     | `Resolvers.CMS.Interactions` → `Reactions.Emotion`                                                   |
| Post、Blog、Changelog、Doc | `AddToCollect`、`RemoveFromCollect`                                              | `Resolvers.Accounts.Relationships` → `Accounts.CollectFolders.Commands.Add/Remove` → `CollectChange` |
| Comment                    | `UpvoteComment`、`UndoUpvoteComment`、`EmotionToComment`、`UndoEmotionToComment` | Comment mutation resolver → CMS Interactions → `InteractionResponse`                                 |

请求经 GraphQL Authorize 与 FrontDesk 定位，Resolver 进入 CMS Interactions 或 Accounts CollectFolders。命令通过 Receipt pipeline、事务准入及 Fact 变化登记 InteractionEvent，提交后由 ArticleStats 和 Interaction Projection 或 Comment InteractionResponse 组装原生字段。收藏额外读回 folder。异步 Dispatcher、Stats、Preview 的手工追平在请求采样窗口之外执行。

原 Registry 在起始版本运行 28 项全部通过（13.3s），详细归因运行 23 项全部通过（9.9s）。新增跨类型和密集评论基线测试 5 项全部通过（19.3s），采集 264 个有效请求。该测试使用 Scenario 导出的真实前端 GraphQL 文档，使用隔离测试库和真实业务夹具。

| 入口           | 首次 SQL | 撤销 SQL | 首次重放 SQL | 撤销重放 SQL |
| -------------- | -------: | -------: | -----------: | -----------: |
| Post 点赞      |       13 |       13 |            9 |            9 |
| Post 收藏      |    49–50 |       51 |           25 |           26 |
| Post 表情      |       43 |       44 |           24 |           25 |
| Comment 点赞   |       39 |    38–39 |           11 |           12 |
| Comment 表情   |    41–42 |    41–42 |           11 |           12 |
| Blog 点赞      |    37–38 |       38 |           23 |           24 |
| Blog 表情      |       42 |       43 |           23 |           24 |
| Blog 收藏      |       48 |       50 |           24 |           25 |
| Changelog 点赞 |    37–38 |       38 |           23 |           24 |
| Changelog 表情 |       42 |       43 |           23 |           24 |
| Changelog 收藏 |       48 |       50 |           24 |           25 |
| Doc 点赞       |    49–50 |       50 |           23 |           24 |
| Doc 表情       |       54 |       55 |           23 |           24 |
| Doc 收藏       |       60 |       62 |           24 |           25 |

Registry 默认基线 32 个样本包含请求进程 837 条与关联子进程 128 条 SQL，候选扩展为 80 个样本（请求 1,821 条、子进程 118 条）。两轮详细归因与默认模式的未归属 SQL 样本总数均为 0。场景集合含新增 Blog、Changelog、Doc 矩阵，原始总量不能直接当作节省比例。预期错误样本为收藏重复的 4702，其他样本按各自正确性断言执行。

归因显示 Article 前台完整详情读取含正文投影、作者、资产、标签、生命周期等。Article 私人结果的三次维度读取还加载成员预览，而命令选集本身只需要私人状态与公开版本。Comment 前台身份定位已经较轻，事务内重复社区解析、Binding、父文章读取和事件来源可进一步核查；Comment 选集包含实际成员预览，必须保留其查询意义。S1 条件 Fact 写入在普通 Article 之间可复用，Doc 保留独立准入边界。

## 历史成果复用清单

| 历史提交  | 历史优化点                           | 当前实现                                             | 复用分类        | 实际处理                                         |
| --------- | ------------------------------------ | ---------------------------------------------------- | --------------- | ------------------------------------------------ |
| 9b4e09299 | 轻量身份                             | S1 Post 点赞 identity view                           | 需要适配        | 推广至收藏、表情及其它 Article 点赞              |
| 371733709 | Binding、Community、Stats 同次读取   | S1 ArticleStats.for_article                          | 已由 S1/S2 继承 | 复用已有读回                                     |
| aaef1e569 | 私人状态同一快照                     | S1 Fact、ReactionStats、StatsPublicationFence 单查询 | 需要适配        | 扩展到其它 Article 命令                          |
| bed90a89f | Article 收藏和表情                   | 完整详情和通用 viewer_state                          | 需要适配        | 复用 identity 与命令私人快照                     |
| 156d38680 | Doc 及 Comment 共享投影              | 当前 Stats/Preview 独立发布                          | 需要适配        | Doc 使用轻量身份及私人快照；Comment 保留实际预览 |
| 783ff0bbe | 密集 Comment 投影                    | AsyncRead                                            | 需要适配        | 受控 1/10/50 条评论命令采样                      |
| ffb3f500c | 迁移路径缓存协调                     | 公开与私人版本独立                                   | 需要适配        | 核对 canonical path，并保留观察序号              |
| ba5c5b611 | 请求竞争保护                         | TanStack Query                                       | 需要适配        | 取消旧路径请求并重新获取                         |
| 48c20936e | 批量缓存并发协调                     | TanStack Query                                       | 需要适配        | 保留同批其它条目已生效更新                       |
| 5386e69aa | Ticket 与列表交互、按钮 aria-pressed | 当前缓存与独立发布模型                               | 留待 S4         | 实际 Ticket/列表浏览器流程和按钮状态单列验收     |

| 1568fb421 | 交互重试矩阵 | 当前乐观执行器及恢复测试 | 已由 S1/S2 继承 | 按现行回执与观察版本测试 |
| 0f6dc4736 | SQL 与恢复基线 | S1 SqlCapture 与恢复用例 | 已由 S1/S2 继承 | 使用当前采样及真实选集 |
| 5b4a16d52 | B4 响应字段决策 | 当前 GraphQL Schema | 已由 S1/S2 继承 | 保留原生字段和数值语义 |
| afe5abb10、b9d26ba6c | 浏览器 SQL 与 Preview | 独立成员预览合同 | 留待 S4 | 完整点击与浏览器验证 |
| d3723d4b6、03fb2b744 | SQL 样本及请求归因 | S1/S2 现行采样工具 | 已由 S1/S2 继承 | 基准窗口和详细诊断分开 |
| e48c26dcf、963556789、b5735d348 | 持续负载和窗口计时 | S2 固定速率及排空工具（含 e69a450b5） | 留待 S5 | 正式容量及压测预算另行复测 |
| 8d63ab7fa、d3d3fc14e | 历史实施验收与修复记录 | 原专项历史证据 | 已被当前架构替代 | S3 重新建立同版基准 |

历史同步统计及 Bitmap 读取设计由当前 Fact、可靠事件和异步发布取代。历史压测计时与样本边界方案由 S1、S2 的现有工具覆盖，S3 复用当前 SqlCapture、SqlCase。

## 证据

- [Registry 基线](interaction-s3-evidence/registry-baseline.ndjson)
- [Registry 基线详细归因](interaction-s3-evidence/registry-baseline-attribution.ndjson)
- [跨类型及密集 Comment 基线](interaction-s3-evidence/entry-baseline.ndjson)

复现环境为 macOS arm64、Elixir 1.20.5/OTP 29、PostgreSQL 14.23（Homebrew）、S3 登记的 secondary 测试数据库 `groupher_groupher_40051331_40051331e3dc284e_test`。使用独立 Mix 依赖和 `_build`，由 S2 兼容缓存克隆，正常编译。串行使用默认测试 Repo 20 连接，单请求按序执行，后台发布在测量窗口外手工追平。前端依赖从 pnpm store 离线安装。

```bash
pnpm scenario:run post.upvote post.undo-upvote post.collect post.emotion comment.emotion comment.upvote comment.page --check sql --output "$output"
```

详细诊断设置 `SCENARIO_SQL_ATTRIBUTION=1`。基准串行测试在 `backend/api` 执行，`SCENARIO_GRAPHQL_DIR` 指向 Scenario 导出的文档目录。

```bash
INTERACTION_S3_SERIAL=1 INTERACTION_S3_COLD=50 INTERACTION_S3_STEADY=100 \
SCENARIO_GRAPHQL_DIR="$documents" SCENARIO_SQL_REPORT="$output" MIX_ENV=test \
mix test test/performance/interaction_s3/serial_test.exs --include performance --seed 0 --max-cases 1
```

## 候选施工与初轮验收

生产 backend 提交 `c5c1f5165108192d965917db842f172f76247a3d`，前端缓存提交 `4840e6405a183dec6cc84a4baae14f37d55d1322`。串行候选使用 `d2ce44a33c70369386c00ec9b31fe33fd410446e`，该版本包含场景 alias 修正和完整生产候选。最终测试工具补充提交为 `d516c8ea78b7bbb9a90e243d957787bb5284623d`（仅测试及场景注册）。实际加载的五个代表模块的源码与 BEAM 路径均位于 S3 checkout，见[模块来源核对](interaction-s3-evidence/candidate-module-source.txt)。S3.0 的原生入口短基线和详细归因在生产源文件修改前完成。完整串行基准 VM 从未修改的起始版本先行编译并启动，源文件施工期间没有重新编译业务模块，待该 VM 结束才编译候选。正式串行基准已在起始版本的独立 ExUnit VM 完成，共 7,368 个样本，5 项通过，耗时 875.1s。候选的注册场景独立运行 38 项，0 失败（14.3s），详细归因运行 33 项，0 失败（13.4s）。

| 入口           | 首次 SQL（候选） | 撤销 SQL（候选） | 首次重放 SQL（候选） |
| -------------- | ---------------: | ---------------: | -------------------: |
| Post 点赞      |               13 |               13 |                    9 |
| Post 收藏      |               33 |               33 |                   10 |
| Post 表情      |            24–25 |               24 |                    9 |
| Comment 点赞   |               33 |               32 |                   11 |
| Comment 表情   |               34 |               33 |                   11 |
| Blog 点赞      |               14 |               13 |                    9 |
| Blog 表情      |               25 |               24 |                    9 |
| Blog 收藏      |               33 |               33 |                   10 |
| Changelog 点赞 |               14 |               13 |                    9 |
| Changelog 表情 |               25 |               24 |                    9 |
| Changelog 收藏 |               33 |               33 |                   10 |
| Doc 点赞       |               36 |               35 |                    9 |
| Doc 表情       |               37 |               36 |                    9 |
| Doc 收藏       |               45 |               45 |                   10 |

新命令首次执行偶尔因认证用户活动更新时间增加一条 SQL。S1 原注册选集保持 `13/13/9/9`。收藏重复语义的既有 4702 错误保留，SQL 24→10。Article 结果投影去掉了三个分别读取维度的查询中重复的预览加载，剩余公开 Stats 和私人 Fact 各有独立快照。Comment 的真实选集需要预览和父文章归属，保留这些读回。当前事务锁、Receipt、事件登记、命令日志以及 doc 站点权限读取仍计入前台成本。

已确认一次合并 folder 更新的初版会重置其它主题计数，新增混合主题回归后修正为完整保持原 embed 身份和字段、在行锁内一次更新。同类收藏测试复跑 36 项全部通过（8.7s）。Interaction、Gate、Command、Accounts、GraphQL 写入口针对性套件 313 通过、27 跳过，0 失败（43.7s）。跳过项含独立数据库并发测试，单独运行。前端两个缓存套件 44 项通过（3.90s），当前 optimistic execute、Article/Comment 回执、Comment 缓存和 cmdIntent 恢复相关五个套件 65 项通过（2.61s），合计 109 项。Core 3,150 个文件类型检查通过。

- [最终 Registry](interaction-s3-evidence/registry-candidate.ndjson)
- [最终 Registry 详细归因](interaction-s3-evidence/registry-candidate-attribution.ndjson)
- [完整串行基线](interaction-s3-evidence/serial-baseline.ndjson)
- 原生选集位于 `interaction-s3-evidence/graphql/`，例如 [UpvotePost](interaction-s3-evidence/graphql/UpvotePost.graphql)

## B1 同口径串行对照

基准为起始 `e8d375fb03a5929ff3dbd486542618bd6b483332` 的生产模块，候选 `d2ce44a33c70369386c00ec9b31fe33fd410446e`。各 Article 类型各 50 个新资源、3 轮固定资源预热、100 轮固定资源测量，每轮包含点赞、撤赞、表情添加、取消、收藏及取消，每个动作均同 ID 重放。每类首次操作有效变更率 100%，重放请求不新增 Fact 变化，完整采样请求有效变化率为 50%。新资源指新建 Article，并非 VM 冷启动；每个夹具使用独立已登录 actor，固定资源轮使用同一 actor。两轮均采集 7,368 个请求，5 项全部通过，基准 875.1s，候选 499.8s。各方向的正常样本关闭详细归因，不含手工发布窗口，数据以测试 Endpoint 的真实 GraphQL 响应取样。

这是跨项目 B1 前台成本节点，生产功能和消费职责保持 S2 版本。B0 的完整系统容量复测独立开展。测试应用不启动 Oban-backed 后台 jobs，每个动作之后手工执行 Dispatcher、Stats、Preview 追平，Notification、Analysis、Ticket、Search、Cache 等可靠交付职责保持当前代码和来源登记。后台发布的成本、系统资源上限以及真实浏览器反馈不计入本表。

按相同场景组合汇总，排除 144 个预热样本，两侧各 7,224 个正式请求。总 SQL 241,721→131,537（下降 45.6%），累计 query 时间 256.286→159.003s（下降 38.0%），累计 queue 时间 28.944→10.582s，累计 decode 时间 0.218→0.097s。HTTP 请求级合并分布 p50 32.1→18.7ms、p95 160.2→102.5ms、p99 351.6→311.4ms。此汇总反映同一测试组合，单独入口的尾分位波动及反序验证见后文。

下表为固定资源 100 轮首次有效操作的中位数及尾分位，SQL/行数为真实执行，query、queue、decode 为每个请求的 SQL 汇总中位数。延迟和数据库时间单位 ms，响应体为字节范围。全量 120 个组（包括重放、新资源、密集 Comment）的 p50、p95、p99、范围及文档哈希见[汇总](interaction-s3-evidence/serial-summary.json)。 汇总工具核对每个组样本数和 GraphQL 文档哈希完全一致；各组响应字节中位数的最大差值为 2 字节，完整字段仍由正确性断言和冻结选集覆盖。

| 类型      | 入口                   |   SQL | 事务前/内/后   |   query p50 | queue p50 | decode p50 |    HTTP p50 |      HTTP p95 |      HTTP p99 | 响应字节            |
| --------- | ---------------------- | ----: | -------------- | ----------: | --------: | ---------: | ----------: | ------------: | ------------: | ------------------- |
| blog      | AddToCollect           | 48→32 | 15/30/5→3/28/3 | 16.76→11.88 | 1.78→0.52 |  0.02→0.01 | 34.03→22.62 |  115.14→83.67 | 337.29→346.20 | 1999–2006→1999–2006 |
| blog      | EmotionToBlog          | 42→24 | 15/25/4→3/21/2 | 16.02→11.62 | 1.59→0.53 |  0.02→0.01 | 30.79→21.68 | 125.32→313.62 | 256.81→412.11 | 1688–1695→1688–1695 |
| blog      | RemoveFromCollect      | 50→33 | 15/31/6→3/29/3 | 16.93→14.27 | 1.64→0.63 |  0.02→0.01 | 33.09→26.64 | 121.44→104.90 | 274.91→444.32 | 2005–2012→2005–2012 |
| blog      | UndoEmotionToBlog      | 43→24 | 15/25/5→3/21/2 |  15.27→8.59 | 1.65→0.52 |  0.02→0.01 | 30.04→18.14 |   98.10→74.17 | 335.65→134.87 | 1690–1697→1690–1697 |
| blog      | UndoUpvoteBlog         | 38→13 | 15/20/5→3/10/2 |  13.92→9.18 | 1.68→0.56 |  0.02→0.01 | 27.90→17.84 |  159.30→60.06 | 303.26→187.96 | 1687–1694→1687–1694 |
| blog      | UpvoteBlog             | 37→13 | 15/20/4→3/10/2 |  14.47→8.15 | 1.69→0.56 |  0.02→0.01 | 28.98→16.51 | 120.82→117.17 | 285.80→260.02 | 1683–1690→1683–1690 |
| changelog | AddToCollect           | 48→32 | 15/30/5→3/28/3 | 17.36→12.35 | 1.63→0.55 |  0.01→0.01 | 32.34→24.58 | 181.56→217.22 | 341.01→326.08 | 2011–2018→2009–2016 |
| changelog | EmotionToChangelog     | 42→24 | 15/25/4→3/21/2 |  15.96→8.91 | 1.64→0.47 |  0.02→0.01 | 29.94→20.39 |  205.21→78.15 | 389.43→140.29 | 1705–1712→1703–1710 |
| changelog | RemoveFromCollect      | 50→33 | 15/31/6→3/29/3 | 17.21→13.78 | 1.69→0.54 |  0.02→0.01 | 33.41→25.02 |  96.49→244.02 | 115.79→335.59 | 2017–2024→2015–2022 |
| changelog | UndoEmotionToChangelog | 43→24 | 15/25/5→3/21/2 | 15.79→11.08 | 1.61→0.58 |  0.01→0.01 | 30.15→22.43 | 138.03→148.65 | 228.57→284.43 | 1707–1714→1705–1712 |
| changelog | UndoUpvoteChangelog    | 38→13 | 15/20/5→3/10/2 |  15.05→7.90 | 1.58→0.49 |  0.02→0.01 | 28.52→16.38 | 109.16→105.40 | 248.56→165.14 | 1704–1711→1702–1709 |
| changelog | UpvoteChangelog        | 37→13 | 15/20/4→3/10/2 |  14.83→8.02 | 1.60→0.55 |  0.02→0.01 | 28.45→16.79 |  82.26→112.05 | 275.75→329.40 | 1700–1707→1698–1705 |
| doc       | AddToCollect           | 60→44 | 15/42/5→3/40/3 | 45.86→11.72 | 1.74→0.45 |  0.03→0.01 | 67.15→22.05 | 264.02→112.38 | 391.36→300.63 | 1999–2006→1999–2006 |
| doc       | EmotionToDoc           | 54→36 | 15/37/4→3/33/2 |  41.05→9.51 | 1.66→0.44 |  0.03→0.01 | 59.05→18.84 |  214.01→58.02 | 323.84→320.02 | 1687–1694→1687–1694 |
| doc       | RemoveFromCollect      | 62→45 | 15/43/6→3/41/3 | 47.74→12.68 | 1.71→0.47 |  0.03→0.01 | 67.28→23.22 | 314.60→219.39 | 366.28→321.55 | 2005–2012→2005–2012 |
| doc       | UndoEmotionToDoc       | 55→36 | 15/37/5→3/33/2 |  45.39→9.80 | 1.70→0.44 |  0.03→0.01 | 62.74→19.12 | 216.74→159.16 | 362.88→282.69 | 1689–1696→1689–1696 |
| doc       | UndoUpvoteDoc          | 50→35 | 15/32/5→3/32/2 |  42.09→9.60 | 1.61→0.43 |  0.02→0.01 | 61.65→19.09 |  233.87→86.61 | 552.77→257.57 | 1686–1693→1686–1693 |
| doc       | UpvoteDoc              | 49→35 | 15/32/4→3/32/2 |  41.80→9.32 | 1.72→0.47 |  0.03→0.01 | 65.45→18.30 | 222.78→101.89 | 410.79→319.94 | 1682–1689→1682–1689 |
| post      | AddToCollect           | 49→32 | 16/30/5→3/28/3 | 20.37→11.58 | 1.73→0.50 |  0.02→0.01 | 35.45→22.21 | 208.13→225.59 | 408.45→349.34 | 1998–2005→1999–2006 |
| post      | EmotionToPost          | 43→24 | 16/25/4→3/21/2 |  17.58→8.04 | 1.67→0.48 |  0.02→0.01 | 32.17→17.85 |  168.72→87.59 | 251.23→226.79 | 1688–1695→1688–1695 |
| post      | RemoveFromCollect      | 51→33 | 16/31/6→3/29/3 | 21.99→10.71 | 1.72→0.51 |  0.02→0.01 | 36.95→21.27 | 173.95→238.34 | 374.71→330.92 | 2004–2011→2005–2012 |
| post      | UndoEmotionToPost      | 44→24 | 16/25/5→3/21/2 |  17.54→8.37 | 1.71→0.46 |  0.02→0.01 | 32.07→17.34 | 123.03→103.64 | 147.87→311.38 | 1690–1697→1690–1697 |
| post      | UndoUpvotePost         | 13→13 | 3/10/2→3/10/2  |   7.49→7.62 | 0.49→0.51 |  0.01→0.01 | 16.45→18.84 |   73.50→86.00 | 261.30→323.37 | 1687–1694→1687–1694 |
| post      | UpvotePost             | 13→13 | 3/10/2→3/10/2  |   7.16→6.72 | 0.46→0.46 |  0.01→0.01 | 16.19→15.11 |   97.55→85.14 | 170.97→287.44 | 1683–1690→1683–1690 |

### Comment 规模对照

| 操作                 | 阶段   | 评论数 |   SQL | 返回记录数 | 响应字节 |
| -------------------- | ------ | -----: | ----: | ---------: | -------: |
| EmotionToComment     | first  |      1 | 41→33 |      46→38 |  570→570 |
| EmotionToComment     | first  |     10 | 41→33 |      46→38 |  570→570 |
| EmotionToComment     | first  |     50 | 41→33 |      46→38 |  570→570 |
| EmotionToComment     | replay |      1 | 11→11 |      16→16 |  570→570 |
| EmotionToComment     | replay |     10 | 11→11 |      16→16 |  570→570 |
| EmotionToComment     | replay |     50 | 11→11 |      16→16 |  570→570 |
| UndoEmotionToComment | first  |      1 | 42→34 |      47→39 |  692→692 |
| UndoEmotionToComment | first  |     10 | 42→34 |      47→39 |  692→692 |
| UndoEmotionToComment | first  |     50 | 42→34 |      47→39 |  690→690 |
| UndoEmotionToComment | replay |      1 | 12→12 |      17→17 |  692→692 |
| UndoEmotionToComment | replay |     10 | 12→12 |      17→17 |  692→692 |
| UndoEmotionToComment | replay |     50 | 12→12 |      17→17 |  690→690 |
| UndoUpvoteComment    | first  |      1 | 39→33 |      44→38 |  544→544 |
| UndoUpvoteComment    | first  |     10 | 39→33 |      44→38 |  544→544 |
| UndoUpvoteComment    | first  |     50 | 39→33 |      44→38 |  542→542 |
| UndoUpvoteComment    | replay |      1 | 12→12 |      17→17 |  544→544 |
| UndoUpvoteComment    | replay |     10 | 12→12 |      17→17 |  544→544 |
| UndoUpvoteComment    | replay |     50 | 12→12 |      17→17 |  542→542 |
| UpvoteComment        | first  |      1 | 39→33 |      44→38 |  422→422 |
| UpvoteComment        | first  |     10 | 39→33 |      44→38 |  422→422 |
| UpvoteComment        | first  |     50 | 39→33 |      44→38 |  422→422 |
| UpvoteComment        | replay |      1 | 11→11 |      16→16 |  422→422 |
| UpvoteComment        | replay |     10 | 11→11 |      16→16 |  422→422 |
| UpvoteComment        | replay |     50 | 11→11 |      16→16 |  422→422 |

1、10、50 条评论的同目标命令 SQL 和记录数无规模放大，原始候选测试同时断言该限制。相关分页的正式 Registry `comment.page` 包含多作者、offset/cursor、嵌套及 10/50 规模，最终测试通过，记录规模与指纹可见 Registry 样本。

### 查询来源及剩余成本

表中阶段为事务前/事务内/事务后，实测归因样本选用相同 Registry P0 场景。

| 场景          | 基线    | 候选   | 主要变化                                   |
| ------------- | ------- | ------ | ------------------------------------------ |
| Post 点赞     | 3/10/2  | 3/10/2 | 维持 S1 条件写入                           |
| Post 表情     | 16/25/4 | 3/21/2 | 请求身份、请求社区及命令私人投影           |
| Post 收藏首次 | 17/30/5 | 4/28/3 | 请求身份、绑定、folder 更新及命令私人投影  |
| Post 取消收藏 | 16/31/6 | 3/29/3 | 同上，保留成员关系与重放所需 folder 查询   |
| Comment 点赞  | 5/33/3  | 5/27/3 | 事务内请求社区轻量解析，事件使用已确认社区 |
| Comment 表情  | 5/36/3  | 5/28/3 | 事务内社区复用及单次表情设置读             |

残余公共阶段保留登录身份、Gate 作用域与目标定位；事务内含 Receipt 的 claim、事务会话标记、Fact/事件写入（无变化时不登记事件）、确认、命令日志。Article 普通点赞通过条件写入复用 S1。其余 Article 互动仍执行 MutationLock 的绑定集合、社区 Lifecycle 锁及重新校验，再读 Gate snapshot、权威 Review/Passport 和公开可见性。表情需要当前社区配置；收藏需要 folder 权限、绑定成员关系、行锁、计数、Fact 与 folder 的当前关联以及提交后的 folder。Comment 还需确认父级绑定、资源状态及其独立 Preview 和 solution 回读。Doc 的 `load_doc_site` 保留独立站点、公开树、Lifecycle、Passport 和审核合同，其中多次全局 Passport 查询仍有进一步合并潜力；该共享 Loader 还服务站点管理、编辑等非 Interaction 路径，此次未扩展其加载合同。

当前 Comment 的预览成员、统计和私人 Fact 都是异步架构中的独立发布所有者，历史同步投影 JOIN 的代码没有直接移植。密集场景验证了 SQL 数量和返回记录规模，保留两类维度的独立读取及预览真实选集。

[候选原始串行样本](interaction-s3-evidence/serial-candidate.ndjson) · [对照生成工具](interaction-s3-evidence/summarize.py)

### 尾延迟反序复核

主采样中 96 个 Article 冷/热、入口、首次/重放组合里，88 组 SQL 数量中位数降低，92 组 SQL query 中位数降低，94 组 HTTP p50 降低。14 组 HTTP p95 较基准增加超过 30%，因此补充反序窗口，不能仅从平均收益推断所有尾延迟。

针对前三种 Article，以候选→基准分别执行 10 个新资源及 50 轮固定资源（另有 3 轮预热），每侧 2,268 个请求，3 项全部通过。候选耗时 157.6s，基准耗时 205.4s（含基准 VM 加载过程）。基准通过 `S3Revision` 在独立 VM 从固定 Git SHA 加载 19 个实际变更生产文件和相关 GraphQL 宏消费者，确认原 SQL 数量重现。动态重定义期间的编译器旧模块追踪告警仅出现于历史版本复现，候选正常 `mix compile --warnings-as-errors` 已通过。

Post 的原生首次点赞、撤销的候选与基准详细 SQL 指纹全序列完全相同；反序采样中这两组固定资源 p95 分别 34.8→241.6ms、51.2→235.9ms。与此同时首轮发现的 Post 取消收藏 p95 173.9→238.3ms，反序窗口为 250.8→158.9ms；Blog 表情首次 p95 125.3→313.6ms，反序窗口 208.0→126.1ms。前三种 Article 的 12 个超过 30% 的 p95 波动组，仅 Blog 新资源点赞重放在 10 样本反序窗口再次出现同方向（58.1→113.3ms；36.1→71.3ms，后者 p95 对应最大样本）。

Doc 新资源延迟的两组波动用 50 个新资源、1 轮固定资源追加反序复核，两侧各 648 个请求均成功。点赞首次 p95 首轮 101.0→270.4ms，反序 247.1→33.1ms；撤销收藏重放首轮 91.3→292.5ms，反序 292.1→40.7ms。两组未出现一致方向的持续退化。观察表明本地时间漂移影响了极端分位，SQL 结构相同的对照组亦出现大幅波动。

- [普通 Article 反序样本（候选）](interaction-s3-evidence/reverse-candidate.ndjson) · [基准](interaction-s3-evidence/reverse-baseline.ndjson) · [汇总](interaction-s3-evidence/reverse-summary.json)
- [Doc 反序样本（候选）](interaction-s3-evidence/interaction-s3-doc-reverse-candidate.ndjson) · [基准](interaction-s3-evidence/interaction-s3-doc-reverse-baseline.ndjson) · [汇总](interaction-s3-evidence/doc-reverse-summary.json)

最后对 Blog 新资源点赞重放追加候选→基准的 50 个新资源及 1 轮固定资源（各 648 请求）。这次在测量窗口之外保留该重放的每条 SQL 指纹和耗时。候选 30.3s、基准 93.7s，1 项测试各自通过。该组 p50 28.7→10.4ms，p95 79.0→32.7ms，SQL query p95 66.6→27.3ms。候选两个最高延迟样本中，一个主要耗时为 Article identity 查询，另一个为与基准相同指纹的 users 和 communities 查询。基准三个最高延迟样本的耗时主要分散于完整 Article 定位、pinned_articles、Receipt 和事务边界。主窗口及两次反序的变化方向未持续一致，没有发现优化后的新增 SQL 产生可重复的显著尾延迟退化。本地分位数仍受系统调度和数据库环境影响，不能作为部署 SLA。

- [Blog 归因探针候选](interaction-s3-evidence/interaction-s3-blog-probe-candidate.ndjson) · [基准](interaction-s3-evidence/interaction-s3-blog-probe-baseline.ndjson) · [汇总](interaction-s3-evidence/blog-probe-summary.json)
- [Comment 多维度与旧回执重放](interaction-s3-evidence/comment-switch-candidate.ndjson)（5 个 comment.emotion 场景均通过，含新增切换场景）。

反序复现可在 `backend/api` 运行，先使用 candidate 再使用 baseline；后者仅替换本次独立 VM 中实际改变的 19 个生产模块及 GraphQL 宏消费者。

```bash
INTERACTION_S3_SERIAL=1 INTERACTION_S3_REVISION="$revision" \
INTERACTION_S3_COLD=10 INTERACTION_S3_STEADY=50 \
SCENARIO_GRAPHQL_DIR="$documents" SCENARIO_SQL_REPORT="$output" \
SCENARIO_SQL_ATTRIBUTION=0 MIX_ENV=test \
mix test test/performance/interaction_s3/serial_test.exs --only article_thread:post \
  --include article_thread:blog --include article_thread:changelog --seed 0 --max-cases 1
```

Doc 与 Blog 冷资源补测设置 `INTERACTION_S3_COLD=50 INTERACTION_S3_STEADY=1`，分别选择 `--only article_thread:doc` 与 `--only article_thread:blog`；Blog 增加 `INTERACTION_S3_QUERY_DETAIL=UpvoteBlog`。

## 正确性和前端缓存

普通 Article 条件点赞仍经过当前活跃账号的锁、Gate 公开范围、目标绑定和 Lifecycle 条件，零行写入时区分幂等与拒绝。Doc 保留原独立事务 Gate。对三个普通 Article 类型执行条件 Gate 测试，覆盖游客、错误线程、目标缺失、其它社区绑定、隐藏、归档、社区只读。使用 `TEST_REF_ISOLATED=1` 运行 AdmissionConcurrency、AsyncRuntime、Gate.Access 三个模块（62 项，0 失败，11.1s）；实际同命令并发点赞和撤赞检查本次 Receipt 的 `operation_ref` 对应唯一事件。新增同 Comment 的两个并发表情命令确认各自可靠事件和两份 Fact 均保留。共享 Doc 和独立消费的并发验证沿用现有模块。

发布前的私人态来自 Fact，公开统计仍随 Stats/Preview 独立推进。Article 私人快照路径复用 S1 的恢复、Fence 修复和原始 Receipt 语义，收藏保留额外的 folder 读回。Registry 对照验证写后、同命令重放、重复语义、反向操作后旧命令重放；Comment 各维度重放以及最终公开状态保持正确。

前端 `applyArticleInteractionResult` 按返回的 canonical path 协调公开和私人缓存，沿用各自版本及当前观察序号。旧路径查询取消时先保留同批无关条目的最新值，随后失效旧路径和旧社区 Ticket 反馈，回执与成员预览请求使用确认路径。两项缓存测试套件全部通过，新增覆盖路径重定位、新路径已缓存与未缓存、旧请求迟到、其他账号作用域以及同批独立条目补丁。完整浏览器 S4 未执行。

## 全量测试失败定位与收尾

首轮从 S3 独立空测试库迁移后运行 `MIX_ENV=test mix test --seed 0`，562.2s，3,672 项通过，1 项失败，61 项跳过，115 项排除。失败用例为 `ArticleParticipationTest` 的自然小时、范围与表情权限测试，期望 Heart 新增量 2，实际 0。日志在 UTC 07:59 至 08:00 整点附近结束，测试先写入两份事件、执行月与 720 小时查询，再通过当前系统时间获取单个统计小时。结合源代码和整点日志，判断测试夹具存在跨小时后漏查原始事件的窗口依赖。

再次重新创建 S3 测试库后，按原用例位置定向运行（`mix test test/groupher_server_web/schema/article_participation_test.exs:249 --seed 0`），1 项通过，5 项排除，2.2s。仅修改测试，将统计窗口锚定到当前 fixture 两条 Heart 事件的稳定 Article、actor 与事件类型身份，逐小时精确断言实际事件数，另保留未来桶 partial 且无数值、权限和历史范围断言。修改后全文件 6 项通过（4.2s）。该修正的提交为 `bd6e0652c8787a77ea60dc823bda88decdf69a73`；相对 B1 候选无生产代码差异。由于最终验收测试发生变化，从 S3 专属空库再次运行完整后端套件。 最终 `MIX_ENV=test mix test --seed 0` 执行于 `bd6e0652c` 及 S3 专属 fresh DB，3,673 项通过、0 失败、61 项跳过、115 项排除，549.9s。独立并发测试已在此前显式运行，性能测试按专项命令运行，因此默认套件的 skip/exclude 不代表这些专项未执行；其它仓库默认跳过项保持既有策略。

## 验收清单

| 项目                  | 状态 | 证据                                                                          |
| --------------------- | ---- | ----------------------------------------------------------------------------- |
| R1 起始版本           | 通过 | 固定 e8d375fb0，S2 合并与隔离 worktree                                        |
| R2 历史成果复用       | 通过 | 复用与适配清单                                                                |
| R3 入口覆盖           | 通过 | GraphQL 原生操作清单及样本                                                    |
| R4 SQL 基线           | 通过 | Registry、串行与详细归因证据                                                  |
| R5 S1 防退化          | 通过 | 13/13/9/9 及原生 SQL 指纹                                                     |
| R6 收藏与表情         | 通过 | 减少 Article 详情、重复社区、预览及 folder 计数 SQL，剩余共享 Gate 成本见说明 |
| R7 Comment            | 通过 | 1/10/50 同目标 SQL 与返回记录数一致，正式分页验收                             |
| R8 Doc 和其他 Article | 通过 | 原生选集、身份与回执矩阵；共享 Doc 并发回归                                   |
| R9 Gate / Lifecycle   | 通过 | 条件写入、拒绝矩阵、独立并发验证                                              |
| R10 Receipt           | 通过 | 首次、重放、重复、交错和既有 S1 恢复路径                                      |
| R11 异步架构          | 通过 | Fact、来源、发布及独立消费回归                                                |
| R12 缓存协调          | 通过 | 109 前端测试及 Core 类型检查                                                  |
| R13 性能              | 通过 | B1 双向对照及追加 SQL 耗时探针；本机波动不构成容量 SLA                        |
| R14 工程质量          | 通过 | 定向套件、静态检查、正常编译与最终全量 3,673 通过                             |
| R15 文档              | 通过 | 本报告及原始证据、复现说明、文档检查                                          |
| R16 Git               | 通过 | 独立分支，所有提交在本地                                                      |
| R17 跨项目边界        | 通过 | 保留自动订阅、Search 与现有消费者                                             |
| R18 B1 交付           | 通过 | 固定生产版本、请求选集与逐入口同口径样本                                      |

## 后续边界

- S4 负责真实浏览器完整点击、跨账号、跨页面状态可见性和延迟。
- S5 负责固定速率、压力下后台资源与容量、Stats/Preview 排队、Notification 及 Search/Cache 发布时效，保留 S2 的测量截止逻辑。
- S6 负责长期监控、告警与系统级严格性能预算。
- 跨项目 B0 系统成本复测独立执行；B1 仅是前台请求对照，后续 E0.A、EventHub 与 Search 在各自变更后选择匹配的场景和资源，保留业务功能变化的单独归因。
- Doc 站点 Gate 的共享加载仍有优化潜力，后续 FrontDesk 共享查询改动应保留 S3 使用的身份与命令私有投影契约。

### 重复操作与切换补充基线

使用同一个固定 S3.0 VM 加载工具，对新增 Registry 矩阵和 Comment 表情全部场景补采详细归因，15 项全部通过（51.5s）。这是在生产候选完成后对固定历史生产模块的独立复现，与初始基线和 B1 正常采样分开归档。

| 场景 | 首次 | 重放 | 重复新命令 | 撤销 | 切换 | 反向操作后旧命令 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| blog.collect/matrix | 49→33 | 24→10 | — | 49→33 | — | — |
| blog.emotion/matrix | 43→25 | 23→9 | 41→23 | 42→24 | 42→24 | 23→9 |
| blog.upvote/matrix | 38→14 | 23→9 | 36→13 | 37→13 | — | 23→9 |
| changelog.collect/matrix | 49→33 | 24→10 | — | 49→33 | — | — |
| changelog.emotion/matrix | 43→25 | 23→9 | 41→23 | 42→24 | 42→24 | 23→9 |
| changelog.upvote/matrix | 38→14 | 23→9 | 36→13 | 37→13 | — | 23→9 |
| doc.collect/matrix | 61→45 | 24→10 | — | 61→45 | — | — |
| doc.emotion/matrix | 55→37 | 23→9 | 53→35 | 54→36 | 54→36 | 23→9 |
| doc.upvote/matrix | 50→36 | 23→9 | 48→34 | 49→35 | — | 23→9 |
| post.emotion/matrix | 44→25 | 24→9 | 42→23 | 43→24 | 43→24 | 24→9 |

收藏重复语义的 4702 合同由共用 Accounts 命令的 Post 收藏重复正式场景覆盖；其它 Article 收藏矩阵分别验证首次、重放及撤销，没有重复采样同一个共享错误分支。

Comment 独立表情维度切换 41→33 条 SQL。

[补充基准详细归因](interaction-s3-evidence/matrix-baseline-attribution.ndjson)。从 `backend/api` 使用与 B1 相同的 `SCENARIO_GRAPHQL_DIR`、新输出文件及 `SCENARIO_SQL_ATTRIBUTION=1`，运行 `MIX_ENV=test mix test test/performance/support/s3_baseline_matrix.exs --include performance --seed 0 --max-cases 1`。
