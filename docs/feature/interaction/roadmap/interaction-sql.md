# FrontDesk 与 Interaction 全链路 SQL 优化

> 状态：planned

[现行合同](../README.md) · [SQL 验收指南](../../../infra/tooling/backend-sql-performance.md) · [业务场景验收](../../../infra/tooling/acceptance/scenarios.md)

Scenarios 见[S3～S4 逐入口接入](../../../migrations/business-scenarios.md#互动与基线)、[E7 联合复跑](../../../migrations/business-scenarios.md#事件与真实来源)及[S5～S6 容量和预算](../../../migrations/business-scenarios.md#清理与最终复跑)。

本文 B 编号仅用于原 SQL 专项。[跨项目总计划](../../../migrations/interaction-search-eventhub.md#性能测量)另行定义 B0～B6。Interaction S1、S2 已合入至 e8d375fb0，历史方案按当时范围阅读。

- S3.0 与跨项目 B0 对齐版本，独立测量 GraphQL 前台，开发可并行、正式压测错峰。S3 覆盖收藏、表情、评论和 Doc 等入口，保留 Search Progress 与文档键保护。
- S4 在 /home/xx 验证重试、刷新、私人状态与跨页统计，供 E7 和新检索复跑。S5 按阶段测量读写成本和混合负载，最终核对容量与恢复。S6 待业务范围与口径稳定后冻结预算。

## 原方案

先用普通 Post 点赞和撤赞验证两项收益。第一项是让 FrontDesk 只读取命令需要的文章身份。第二项是让提交后的结果组装复用已确认的路径，减少无关投影读取。B0～B3 保持 GraphQL、前端缓存和 Receipt 持久合同不变。只有测到剩余成本值得承担跨端改造时，才进入 B4 的合同调整。

后续[热点锁审计](post-upvote-minimal-locking.md)记录了共享计数行的竞争。新的写入与投影施工以[Interaction 异步统计与批量消费施工方案](async-reaction-stats.md)为准。

## 批次与完成条件

| 批次         | 完成条件                                                                                                               |
| ------------ | ---------------------------------------------------------------------------------------------------------------------- |
| B0           | 按独立标识交付三张表，核对同轮负载与实际变更分布，按请求和命令分别对账并报告两类吞吐量，附交错重放及混合错误恢复结果。 |
| B1           | 证明详情关联读取已消除，准入、身份、日志归属及错误语义保持一致。                                                       |
| B2           | 对照路径复用与绑定校验方案，记录可消除和必须保留的读取，验证解绑、缺失投影、恢复及跨缓存路径一致性。                   |
| B3           | 私人状态内部快照一致，验证合法空状态、真实版本和失败恢复，登记其他受影响入口。                                         |
| B4（可跳过） | 记录跳过理由，或提供剩余成本归因、跨端一致性和完整操作收益证据。                                                       |
| B5           | 按文章类型和互动操作独立测量，验证事实、版本及副作用。                                                                 |
| B6           | 验证共享 Doc、评论及回复的访问范围、投影与缓存。                                                                       |
| B7           | 汇总完整点击（含 Ticket Feedback）、热点并发和后台交付对照，说明预算依据。                                             |

## B0 历史基线与归因

[PR #646](https://github.com/groupher/groupher/pull/646) 的单个登录用户样本记录了完整 GraphQL 请求。下表后两列是保留事务写入流程时的探索区间，尚未实测，不能用作 CI 门槛。

| 阶段   | 首次点赞实测 | 同 ID 重放实测 | 首次探索 | 重放探索 |
| ------ | -----------: | -------------: | -------: | -------: |
| 事务前 |           16 |             16 |     4～7 |     4～7 |
| 事务内 |           13 |              4 |       13 |        4 |
| 提交后 |            5 |              5 |     2～3 |     2～3 |
| 合计   |           34 |             25 |   19～23 |   10～14 |

两条路径在事务外都执行了 21 条 SQL。即使省去提交后全部读取，首次仍有 29 条。先核对请求入口能让首次和重放共同受益。事务前还包含身份与请求上下文，不能把 16 条都算到 FrontDesk。原评审提出的首次 14～20 条需要更激进的假设，包括提交后仅 0～1 条，现阶段没有证据要求为此改变合同。

B0 固定提交、工作区补丁、身份、选集、夹具、队列及监测条件，用 [PostVotesTest](../../../../backend/api/test/performance/posts/votes_test.exs) 和 [SQL 场景预算](../../../../scenarios/budgets/sql.json) 对照。记录每条 SQL 的阶段、调用来源、用途、次数、耗时与可复用字段。单独归因预加载、Dataloader 和 worker，避免把未归属事件算成节省。历史命令日志表为 `observer.diagnostic_events`，当前工作区使用 `observer.log_events`，对照时按[命令日志入口](../../../../backend/api/lib/groupher_server/cms/logs/command_events.ex)识别。

### 分开测量首次初始化和稳定写入

新 commandId 只说明命令首次执行。采样前还要记录两种独立条件。[Analysis](../../../../backend/api/lib/groupher_server/analysis/metric_event/persist.ex) 按文章和用户查找 ArticleParticipant，缺失才申请参与者标识，老用户参与新文章也可能触发初始化。[Post 首赞](../../../../backend/api/lib/groupher_server/cms/interactions/projection/sync.ex) 首建 PostReactionInfo 后可能另行调用 `stamp_first_post_vote` 取得数据库时间。已有行更新走另一条路径。

| 点赞前 ArticleParticipant | 点赞前 PostReactionInfo | 观察目标                                                                         |
| ------------------------- | ----------------------- | -------------------------------------------------------------------------------- |
| 无                        | 无                      | 两项初始化都可能发生，逐条标出初始化成本。                                       |
| 无                        | 有                      | 新参与者点赞已有互动的文章，隔离参与者初始化。                                   |
| 有                        | 无                      | 先确认正常业务能否形成该状态，再测投影首建。无法形成时记录原因，不纳入产品基线。 |
| 有                        | 有                      | 本人尚未点赞，测已有参与者和投影下的稳定写入。                                   |

准备与读回放在采样窗口外。另测新 ID 重复点赞、同 ID 重放、撤赞、重复撤赞和交错重放，记录本人事实及初始版本。B0 报告标明夹具状态、样本规模、SQL 来源、消费者、必要性、可复用字段和实测耗时。历史 34 条未区分这两项初始化，先核对可比性再校准探索区间，不能把夹具差异计为优化收益。

### 登记独立采样标识

保留[业务 ID](../../../../scenarios/registry/post.json) `post.upvote`，优先用独立 case 区分夹具。当前 [SQL 样本清单](../../../../scenarios/sql-samples.json)和 PostVotesTest 对 first、replay 都只发布 `identity=signed-in`、`size=1`。先运行现有 first，在采样前确认两种记录是否存在、本人是否已赞及投影版本，再映射到下表。新增键是候选名称，尚未登记。

| 执行键                        | 采样条件                                             |
| ----------------------------- | ---------------------------------------------------- |
| `post.upvote/first`           | 现有首次执行样本，保留原始报告与实测夹具的对应关系。 |
| `post.upvote/cold`            | 两种记录均不存在。                                   |
| `post.upvote/new-participant` | 已有投影，需初始化参与者。                           |
| `post.upvote/new-projection`  | 已有参与者，需首建投影。确认产品路径可达后才登记。   |
| `post.upvote/stable`          | 两种记录均存在，本人未赞。                           |
| `post.upvote/duplicate`       | 本人已赞，换新 commandId，验证 UNCHANGED。           |
| `post.upvote/replay`          | 同 ID、同输入重放，记录首次命令的 outcome。          |

若 first 等价于 cold 或其他候选，沿用 first 并注明映射，避免重复采集。同一执行键与维度组合只对应一种夹具。撤赞沿用 `post.undo-upvote`，新 ID 重复撤赞和同 ID 重放分开记录。实施时对齐 Registry、原生测试标签、发布键和样本维度，按计划核对漏采与多采。新增样本缺少可比基准时标为不可比，先报告实测值，不启用严格预算。

### 验证提交成功但结果组装失败

B0 先记录现状，B2、B3 分别回归。以真实点赞和撤赞请求为入口，在确认事务已提交后分别模拟公共快照读取失败、私人状态读取失败。记录 GraphQL 实际错误码，独立读回事实、投影和成功回执，确认失败发生在提交之后。另用明确的事务回滚作对照。

- 目标仍可见且读取恢复时，用原账号、原 commandId 和相同输入重试，检查原 outcome、当前状态和副作用次数。加入中途反向操作，防止旧命令覆盖新状态。
- 恢复前解绑、隐藏或撤权时，验证现行准入和错误分类，不泄露旧状态。若 B4 引入临时结果，同时核对首次与恢复的字段及错误合同。
- 分别观察客户端是否保留命令身份、是否自动重试、乐观回滚后是否重新读取权威状态。覆盖同页重试、同标签页刷新与切换账号，记录页面最终状态。

[命令恢复合同](../../../architecture/cms-command-confirmation.md)规定，无法从 `command_result_unavailable` 推断是否已提交。确认缺失、权限或资源变化都可能导致该错误。[pendingReaction](../../../../frontend/core/query/mutation/optimistic/reactionRecovery.ts)保存结果未确定时的命令身份，[articleReceipt](../../../../frontend/core/query/mutation/articleReceipt.ts)用于已确认状态的缓存追平。两者须分开检查。

按当前前端分支推导，首个 GraphQL 错误带明确编码时，4531（command_resolution_pending）允许同 ID 自动重试一次，4534（command_result_unavailable）会清除待恢复记录。[乐观执行器](../../../../frontend/core/query/mutation/optimistic/execute.ts)失败后通常回滚并安排权威数据校准。需实测原 ID 是否丢失、补读是否成功及用户所见结果。不能由回滚推断服务端未写入，也不能把所有 4534 一律改为自动重试。

### 同一命令的连续错误矩阵

下表依据 [GraphQL 客户端](../../../../frontend/core/lib/graphql/client.ts)与 [Reaction 恢复分支](../../../../frontend/core/query/mutation/optimistic/reactionRecovery.ts)推导，假设已启用恢复且账号与意图不变。第二列仅描述 Reaction 层至多一次的自动重试。核对各次发送的 commandId、错误对象、最终 pending 记录、权威读回和副作用次数。

| 首次结果                                               | 自动重试结果   | 预期 pending 身份与核对重点              |
| ------------------------------------------------------ | -------------- | ---------------------------------------- |
| 4531                                                   | 成功           | 清除，确认同 ID 恢复。                   |
| 4531                                                   | 4531           | 保留，验证刷新后显式重试。               |
| 4531                                                   | 4534           | 清除，检查乐观回滚和权威补读。           |
| 4534 或其他明确业务错误                                | 不重试         | 清除，分别核对已提交和明确回滚两类事实。 |
| 网络 TypeError                                         | 成功           | 清除，首次已提交时不得重复写入。         |
| 网络 TypeError                                         | 明确业务错误   | 清除，第二次失败不能证明第一次未提交。   |
| 网络 TypeError 或无明确码的 HTTP 5xx                   | 同类失败       | 保留，验证后续显式重试。                 |
| HTTP 200 非法 JSON 或缺少 data（GraphQLResponseError） | 成功或同类失败 | 成功清除，连续失败保留。                 |

首个 GraphQL 错误有明确码时优先按码判断，补测 5xx 携带业务码。另测 HTTP 非成功响应的格式错误，以及有 data 但 [点赞结果为空](../../../../frontend/core/query/mutation/article/upvote.ts)的普通 Error，不能一概按 GraphQLResponseError 处理。

### 分开记录认证重放和业务重试

- **后端基线。** [SqlCase.request](../../../../backend/api/test/performance/support/sql_case.exs) 直接向 Phoenix 的 `/graphql` 发送请求，不经过浏览器认证层。使用有效且稳定的登录身份，单独测量一次 GraphQL 请求。
- **浏览器恢复。** `sendReaction` 每次调用 `browserGraphQLRequest` 都会经过 `createAuthFetch`。后者可按需刷新认证并重放一次原请求。分别覆盖仅认证重放、仅 Reaction 重试和两者叠加，验证账号、意图及 commandId 不变。一次业务重试可能对应两次以上的 GraphQL HTTP 请求。
- **完整点击。** B0 恢复记录与 B7 沿用同一口径。按一次用户操作分别记录 Reaction 发送次数、GraphQL HTTP 请求数、认证刷新请求数、命令实际变更次数及每个请求的 SQL。使用请求 ID 关联各次发送，以命令身份核对幂等。刷新成本单列，未采集的请求标明缺口，不按零条 SQL 计算。本轮不调整认证机制。

### 同一轮内保持预期写入类型

每轮在采样窗口外准备足量的用户与文章组合，记录 ArticleParticipant、PostReactionInfo 和本人点赞事实的初始状态。同一轮中，每个预期变更的逻辑操作使用独立 commandId，重试沿用原 ID。连续给同一用户和文章换新 ID 并不能保证每次都改变事实。

| 负载     | 同轮夹具分配                                             | 预期执行路径                 |
| -------- | -------------------------------------------------------- | ---------------------------- |
| 热点点赞 | 多个尚未点赞的用户各对同一篇文章点赞一次                 | 首次执行，CHANGED            |
| 分散点赞 | 多个用户各对独立且尚未点赞的目标操作一次                 | 首次执行，CHANGED            |
| 热点撤赞 | 提前让多个用户点赞同一篇文章，每人撤赞一次               | 首次执行，CHANGED            |
| 重复操作 | 已赞再赞或未赞再撤，使用新 commandId                     | 首次执行，UNCHANGED          |
| 命令重放 | 窗口外先确认命令，窗口内用同一账号、原 ID 和相同输入重发 | Receipt 重放，沿用原 outcome |

比较热点与分散写入时，两组都使用稳定夹具。在窗口外为每个用户与目标文章的组合建立 ArticleParticipant，为每篇目标文章建立 PostReactionInfo。核对本人初始状态一致（点赞前未赞，撤赞前已赞），固定用户数、并发度、请求节奏、选集、窗口时长及后台队列条件，只改变目标集中程度。任一组仍有初始化时，单列其成本，不能把这部分差异归因于锁竞争。

同一篇文章只有一次投影首建，多个用户同时争建时单列竞争场景，不能把整轮都计作冷写入。采样后核对用户与目标组合、事实读回和各类请求数量。若预期变更的负载混入无变化或重放，保留实际分布，说明偏差，修正夹具后再做同类对照。

### 按执行路径和命令结果交叉统计

[命令确认与恢复合同](../../../architecture/cms-command-confirmation.md)规定只有首次取得执行权才执行写入。[点赞重放测试](../../../../backend/api/test/groupher_server_web/mutation/cms/upvotes/post_upvote_test.exs)覆盖两种原始结果。用请求 ID 关联每次尝试，按发起者与 commandId 归组，结合夹具、服务端执行或回执恢复证据及提交结果判定路径。单看 reactionOutcome 或同一 ID 的请求先后无法确定哪次实际写入。保留现有 GraphQL 合同。

| 本次执行路径 | 原命令 reactionOutcome | 本次已提交的点赞事实变更数 |
| ------------ | ---------------------- | -------------------------: |
| 首次执行     | CHANGED                |                          1 |
| 首次执行     | UNCHANGED              |                          0 |
| Receipt 重放 | CHANGED                |                          0 |
| Receipt 重放 | UNCHANGED              |                          0 |

分别记录四组请求数、占比和延迟分布。无变化次数只计首次 UNCHANGED，重放次数合计两个重放组。明确回滚、未到达命令层及无法判定路径的请求单列，保留在请求总数中。提交后响应失败要分别记录请求失败与已确认的事实变更，后续恢复不能重复计入变更。

### 用 CommandEvents 核对执行路径

优先复用 [Receipt Runner](../../../../backend/api/lib/groupher_server/cms/command/receipt/runner.ex) 与 [CommandEvents](../../../../backend/api/lib/groupher_server/cms/logs/command_events.ex)。事件描述本次尝试经过的执行路径，按下表限定证据范围。

| 事件                  | 能说明什么                                              | 单凭事件无法判断什么                                 |
| --------------------- | ------------------------------------------------------- | ---------------------------------------------------- |
| `command.committed`   | 首次执行完成确认流程，结果可能为 CHANGED 或 UNCHANGED。 | 是否发生事实变更、准确提交时间。                     |
| `command.recovered`   | 本次成功恢复已有确认。                                  | 原结果为 CHANGED 也不能据此认定本次有新写入。        |
| `command.rolled_back` | Runner 将本次尝试归类为回滚。                           | 原命令是否已经提交。恢复事务回滚不会撤销先前的提交。 |
| `command.unknown`     | 本次确认结果待定。                                      | 命令最终成功或失败。                                 |

首次确认和恢复的日志在事务内记录，事件时间不能代替数据库提交时间，duration_ms 也不覆盖完整 HTTP 请求。缺少 HTTP 请求或社区上下文时可能跳过记录，记录失败时可能丢弃事件。核对缺失关联及 `[:groupher, :logger, :dropped]` 遥测，不能因缺日志就判定未执行。日志仅辅助归因，无需为采样修改 GraphQL 合同。

### 请求级与命令级分别对账

1. **请求级。** 按 `http_request_id` 逐次记录首次发送、认证重放和业务重试，保留各次耗时、HTTP 与 GraphQL 结果、错误码及 Runner 事件。分别记录客户端超时、服务端回滚分类和待确认状态。每次尝试独立计入对应的请求统计，后续恢复成功也保留前一次失败。
2. **命令级。** 按 `initiator_type + initiator_key + command_id` 汇总尝试，核对操作、目标与意图是否一致。用 `operation_ref` 关联确认与恢复，失败事件可能缺少该字段。结合 Receipt 的原始 outcome、服务端执行与提交证据及独立事实读回，分别记录是否提交、是否改变事实、所属窗口和是否已计入有效写入。每个已确认提交的 CHANGED 命令只计一次。禁止用最后一条事件覆盖原确认结果，也不能只根据当前赞数反推历史。证据不足时保留未判定状态并注明缺口。

例如，同一命令依次出现 `command.committed`、`command.recovered`、`command.rolled_back`。若首次 CHANGED 已确认提交，第三次尝试因 Confirmation 解码失败返回 [4534（command_result_unavailable）](../../../architecture/cms-command-confirmation.md)，请求级保留三次尝试及最后一次失败，命令级仍只计一次有效变更。若仅观察到最后一次失败，须继续核对原回执和提交证据，不能判为从未提交。

### 固定采样窗口与跨轮对账

每轮固定起止时间，采用左闭右开窗口 `[t0, t1)`。预热、夹具准备和对账在窗口外完成。记录窗口内发起数、完成数、业务成功数与成功率，以及窗口结束时仍在途的请求数。单列客户端已超时但服务端结果仍待确认的命令。认证刷新与其他补读另列。

| 指标           | 统计口径                                                                                                     |
| -------------- | ------------------------------------------------------------------------------------------------------------ |
| 请求吞吐量     | 窗口内完成的 Mutation 请求数除以窗口秒数，按请求完成时间归属。                                               |
| 有效写入吞吐量 | 窗口内实际提交的点赞或撤赞事实变更次数除以窗口秒数，按命令身份去重。点赞再撤赞计两次，不能用净赞数增量代替。 |
| 迟到提交       | 本轮发起、在 t1 或之后提交的命令单列对账，不计入本轮吞吐量，也不混入下一轮夹具。                             |

停止发起请求后，等待在途结果并按命令身份核对 Receipt、事实与请求记录。区分提交晚和确认晚。若能证明窗口内已提交，即使响应超时或窗口后才查到回执，仍归原窗口一次。只能确认最终提交、无法证明提交时间时，单列时间归属未知的数量，注明吞吐量证据缺口。保留未决清单，下一轮隔离这些请求和目标，避免重复计数或污染初始状态。

### B0 交付三张表

详细 SQL 归因和正常性能采样分开运行，固定版本、夹具、选集和负载，分别注明监测开关。每轮在窗口外恢复等价的初始状态，避免连续点赞把冷写入变成无变化操作。

| 报告          | 每行记录                                                                                                                                                                                                                                                            |
| ------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 场景基线      | 执行键、身份与规模、两种记录的初始状态、本人事实、初始版本、执行路径与命令结果的预期及实际分布、事务前／事务内／提交后 SQL 数及合计、可比性。                                                                                                                       |
| 逐条 SQL 归因 | 请求 ID、执行序号、阶段、来源模块、查询指纹及出现次数、目的、实际消费者、耗时、必要／可复用／可消除的判断与依据。逐项核对场景总数，单列无法归属的事件。                                                                                                             |
| 性能基线      | 场景、并发与窗口起止、发起数、完成数、期末在途数、有效样本数、业务成功数与成功率、窗口内有效变更数、迟到提交与未决数、各组请求 p50／p95／p99、请求吞吐量、有效写入吞吐量、连接池等待。使用正常负载下的请求耗时分布，不从单次 ExUnit 采样或 SQL 耗时之和推算分位数。 |

附两组初始化条件核对结果、可相互追溯的请求级与命令级对账明细、CommandEvents 关联缺口、跨轮归属及交错重放和混合错误矩阵的实测结果。按三表分别估算 B1、B2、B3 能消除的查询，标出仍需验证的假设，再决定是否调整首次 19～23 条和重放 10～14 条的探索区间。

## B1 仅为 Post 点赞和撤赞使用轻量身份

[Mutation 声明](../../../../backend/api/lib/groupher_server_web/schema/helper/mutations.ex)先校验登录，再经 [FrontDesk 中间件](../../../../backend/api/lib/groupher_server_web/middleware/front_desk.ex)解析路径。[默认详情](../../../../backend/api/lib/groupher_server/cms/front_desk/article.ex)还读取发布内容、作者及用户、资源引用、评论参与者、社区和快照标签、类型扩展。用带正文、附件、标签和评论的文章对照简单夹具，区分条件加载和固定开销。

先在现有 mutation 宏的 Post 点赞与撤赞分支验证中间件透传 `thread: :post, view: :identity`。只有实测发现现有入口缺少必要能力时，才考虑新增 FrontDesk API 或专用查询。文章 ID、thread、请求社区和 Binding 的 inner_id 可用于命令与返回定位。保留公开 Gate scope、投影完整性和社区板块启用检查。中间件会从作者计算 `passport_is_owner`，轻量身份缺少作者，须核对实际消费者。只在确认不依赖作者的 Post 两个入口启用，避免改变其他 mutation 的默认行为。

[事务内 Gate](../../../../backend/api/lib/groupher_server/cms/gate/access/query.ex)仍以文章 ID 和请求社区约束事实写入，核对 Binding、文章生命周期与社区可写性。Binding 的 `FOR KEY SHARE` 不能单独证明其他状态竞争安全。分别覆盖作者、非作者、临时登录、匿名、不可见、板块禁用、准入变化、删除和解绑，核对错误语义与回滚。保持请求社区日志归属。

## B2 复用已定位的路径

[CommandResult.build](../../../../backend/api/lib/groupher_server/cms/interactions/command_result.ex)主动读取两类状态。单独缩减 GraphQL 选集无法省去这些读取。下表是根据代码推导的五个候选来源，需与 B0 逐条匹配。

| 读取                                                                                             | 消费者及处理建议                                                                                                       |
| ------------------------------------------------------------------------------------------------ | ---------------------------------------------------------------------------------------------------------------------- |
| [ArticleBinding](../../../../backend/api/lib/groupher_server/cms/articles/bindings/persist.ex)   | 取得局部编号。先确认首次、无变化和重放各自在哪一步保证绑定有效，再复用路径。                                           |
| Community preload                                                                                | 使用已定位的请求社区和 slug，避免按 ID 再加载。                                                                        |
| [公共 snapshot](../../../../backend/api/lib/groupher_server/cms/article_stats.ex)                | 一次查询组合 ArticleStats、ReactionInfo 和聚合的 EmotionInfo。保留缺失投影错误，单独核查有参与者时 ShadowSync 的读取。 |
| [私人固定状态](../../../../backend/api/lib/groupher_server/cms/interactions/projection/query.ex) | 提取本人点赞、收藏和互动版本，检查预览批次和待投递 Outbox 查询能否移除。                                               |
| 私人表情                                                                                         | 只取本人表情，评估能否与固定状态同一查询返回。                                                                         |

参考 `ArticleStats.for_post_comment_result` 使用已定位路径的做法。现有 `Bindings.get` 也会发现提交后解绑。需用解绑和重放测试证明复用不会绕过必要校验，无法证明时保留必要读取。共享 Doc 还需保证返回的是访问社区的编号。

### Binding JOIN 先验证再选型

以下是候选设计，尚未测量。先以现有独立查 Binding、预加载 Community、读取公共快照为基线，确认每一步在真实请求中返回什么、承担什么校验。对照两种候选：

1. 直接使用 FrontDesk 的 inner_id 和社区上下文。验证提交后解绑时，是否仍能在必要时发现绑定失效。
2. 在公共快照查询中按文章 ID 和请求社区 ID 关联 ArticleBinding，返回当前 inner_id。验证能否同时省掉独立 Binding 查询和 Community 预加载，并保留提交后的绑定检查。

分别对首次变更、新 ID 无变化和同 ID 重放检查以下条件：

- 在定位后、提交后和重放前分别安排解绑或重新绑定，核对返回编号和错误。社区改名时比较复用旧 slug 与重新加载的结果。绑定存在仍需满足对应的 Gate 准入。
- 分开构造 Binding 缺失、统计投影缺失及二者都缺失的情况。普通 INNER JOIN 可能都返回空行，须保留原有 binding_not_found 与投影错误的区别及优先级。
- 固定夹具与选集，对照实际 SQL、执行计划、返回行数、数据库耗时和请求延迟。确认 JOIN 不会放大聚合结果或拖慢热点请求。

只有语义等价且收益可复现时才采用候选。无法证明时保留现行必要读取，并记录原因。B2 的完成不以采用 JOIN 为条件。

### 请求与返回路径不一致时的缓存验收

先核对普通 Post 和共享 Doc 各自能否通过产品入口修改社区 slug、解绑再绑定或更换编号，以及这些变化能否发生在定位与返回之间。尚未复现的时序只记录为风险。仅关联 ArticleBinding 能取到当前 inner_id，无法证明社区 slug 最新。若合同要求读取最新 slug，对照关联 Community、已有权威来源和保留必要读取的成本。

[结果协调](../../../../frontend/core/query/mutation/article/result.ts)用服务端路径更新[公共统计](../../../../frontend/core/query/articleStats.ts)，用请求路径构造[私人缓存键](../../../../frontend/core/query/viewer.ts)。[点赞操作](../../../../frontend/core/query/mutation/article/upvote.ts)的乐观更新、本地回执和成员预览也按原目标定位，Ticket Feedback 失效则使用返回社区。若请求为旧社区的 Post 12，响应为新社区的 Post 12，可能出现旧路径保留乐观值、新路径没有已缓存查询可更新的情况。

对三种候选分别检查新路径已有缓存和无缓存两种情况。对照原请求、两份返回路径及实际文章和社区身份，核对列表、详情、私人状态、回执恢复、预览请求与 Ticket 失效范围。不同目标不得混写，旧路径的乐观状态须可清理。先确认问题可达，再决定是否拒绝合并或失效补读，并统计新增请求。

## B3 保留完整合同，保证私人快照一致

[viewer_rows](../../../../backend/api/lib/groupher_server/cms/interactions/projection/query.ex)先查固定状态再查表情。[表情写入](../../../../backend/api/lib/groupher_server/cms/interactions/projection/sync.ex)更新 EmotionInfo 并推进统一互动版本。若先读到版本 100，另一页面随后提交表情和版本 101，第二次查询可能读到新表情，最终却返回版本 100。此时两个同版本响应可能携带不同表情，客户端无法靠版本区分。该窗口来自代码推导，尚未并发复现。

公共互动计数与其版本、私人点赞和收藏及表情与其版本，各自必须来自同一数据库快照。公共与私人可以观察到不同版本，成员预览独立使用 preview revision。

用独立连接控制提交顺序，在旧路径两次读取之间让同一用户添加、切换或取消表情。验证改后响应只能是完整的变更前或变更后状态，同时核对点赞和收藏。登记共用 viewer_rows 的单条、批量及其他读取入口，区分本批已验证范围和剩余风险。若只改 CommandResult，其他入口仍需独立验证。

[Projection.article_state](../../../../backend/api/lib/groupher_server/cms/interactions/projection.ex)只消费路径、interactionRevision、viewerHasUpvoted、viewerHasCollected 和 viewerEmotion。评估用一条 Ecto 查询读本人 bitmap、版本和表情，避免构造成员列表、预览版本及 pending 状态。验证无表情、多用户表情和空投影时的返回语义。单独的成员直读仍需要 pending 与预览版本。

先比较公共快照加私人查询的成本。两次读取允许观察到不同版本，分别保留真实 revision。若剩余耗时、响应体和传输成本可接受，保留现有 [ArticleReactionResult](../../../../backend/api/lib/groupher_server_web/schema/cms/spec.ex)，无需改动客户端。

### 区分合法空状态与异常缺失

[公共读取](../../../../backend/api/lib/groupher_server/cms/article_stats.ex)以 ArticleStats 为基础，左连接 ReactionInfo 与表情聚合，固定计数和互动版本缺省为零。[现有测试](../../../../backend/api/test/groupher_server/cms/interactions/projection_test.exs)覆盖 Post 首赞建行和排序时缺行与零计数等价。B0 记录下列读回，B3 用相同夹具检查 JOIN 和聚合空值是否改变语义。

| 状态                                           | 验证要求                                                                                 |
| ---------------------------------------------- | ---------------------------------------------------------------------------------------- |
| ArticleStats 基础行缺失                        | 保留公共投影缺失错误。                                                                   |
| 从未互动，ReactionInfo 未建行                  | 允许初始零计数、版本 0、本人未赞且未收藏。                                               |
| ReactionInfo 存在但计数为零                    | 保留实际版本。例如首次点赞再撤赞后计数为 0，版本为 2。                                   |
| 固定投影存在，本人未赞或未收藏                 | 对应字段为 false，其他用户的事实不能改变本人状态。                                       |
| 无表情事实，EmotionInfo 无行                   | 本人表情为空，固定状态仍能返回。                                                         |
| 有有效事实但投影异常缺失，或两次读取间投影消失 | 独立核对事实、版本、错误和恢复结果，记录审计或修复需求。避免给正常请求增加逐次事实查询。 |

B3 首先验收普通 Post 点赞、撤赞的命令返回。单条、批量、评论和预览消费者分别登记。成员预览仍需 pending、latest_users 和 preview_revision，仅在读取需求一致时提取共用查询。

## B4 可选的写入结果复用与合同调整

B3 结束时记录决定。若正确性通过且延迟、吞吐和数据库成本达到本轮目标，跳过 B4，直接进入 B5。探索区间本身不触发改造。

| 剩余主要成本   | 后续处理                                                                                                           |
| -------------- | ------------------------------------------------------------------------------------------------------------------ |
| 认证或身份解析 | 回到对应入口核对重复加载。                                                                                         |
| 热点锁         | 优先分析取锁等待和持锁区间。                                                                                       |
| 成员预览       | 检查直读、退避重试、合批及调度。                                                                                   |
| 公共快照       | 先排查查询计划、ShadowSync、无关大字段及保留合同的查询优化。只有合同要求的数据仍是主要成本时，才评估完整互动投影。 |

临时结果复用可以独立评估。若仍需回读同一完整快照且没有实测收益，保留现有结果组装方式。

### 命令事实与当前状态

[点赞写入](../../../../backend/api/lib/groupher_server/cms/interactions/reactions/upvote.ex)把[计数更新](../../../../backend/api/lib/groupher_server/cms/interactions/projection/sync.ex)返回的 id、赞数、互动版本和数据库时间交给 Analysis，随后仅返回目标与变更结果。[UpvoteConfirmation](../../../../backend/api/lib/groupher_server/cms/interactions/reactions/upvote_confirmation.ex)持久化目标 ID、类型、操作和 outcome。若能省去实际查询，可用[现有临时结果机制](../../../architecture/cms-command-confirmation.md)通过 `transient_fields` 和 `execution_result/2` 在严格 decode 后补回首次结果，保持 Receipt JSON 不变。

| 路径              | 返回语义                                                                                                |
| ----------------- | ------------------------------------------------------------------------------------------------------- |
| 首次 CHANGED      | 仅在字段属于同一可靠快照时复用投影。若仍需回读完整投影，先证明传递临时字段有收益。                      |
| 新 ID、事实无变化 | 返回 UNCHANGED，读取当前权威状态。不得重复推进版本、写统计事件或投递副作用。                            |
| 同 ID 重放        | 恢复原 outcome，临时字段为空，按当前可见范围读取状态。重放是内部路径，对外仍只有 CHANGED 和 UNCHANGED。 |

例：A 点赞成功但超时，赞数 11、本人已赞、版本 101。B 撤赞后赞数 10、本人未赞、版本 102。此时重放 A，若无其他写入，返回 A 的 commandId 和 CHANGED，同时显示 10、未赞和 102。原命令的 previewRequested 可再次触发客户端核对，服务端不得重复产生待办。不能用首次赞数拼接较晚读取的收藏或表情并标成同一版本。

### 三种返回方案

1. **保留现有合同，优先采用。** 公共 snapshot 已合并查询，删除浏览或评论字段未必减少 SQL。先测 B1～B3 对数据库、响应体及延迟的影响。
2. **返回完整互动投影，按需采用。** 如果公共快照仍有显著成本，保留 commandId、reactionOutcome、previewRequested、路径及完整私人 InteractionState。公共部分返回 upvotesCount、collectsCount、emotionCounts、interactionRevision 和对应互动快照时间。只更新互动字段，不能给浏览、评论延长新鲜期。冷缓存缺少完整统计时明确补读策略并计入点击成本。
3. **每个操作只返回自身字段，暂缓。** 需要分字段版本或等价的局部合并、过期和恢复规则，会扩大数据模型和客户端并发处理范围。只有完整投影成本仍无法满足实测目标时再评估。

[公共缓存](../../../../frontend/core/query/articleStats.ts)已经按浏览、互动、评论分别合并。同一互动版本覆盖赞数、收藏数和表情计数。假设版本 100 的缓存为 10 赞、5 收藏、3 个表情。其他用户先收藏再添加表情，版本推进到 102。自己点赞后仅收到 11 赞和版本 103，直接合并会把旧的 5 收藏和 3 个表情也标为 103，正确值应为 6 和 4。旧响应会被拒绝，等版本冲突还会触发遥测和失效。因此只补收藏字段仍不完整。

若调整合同，同批更新[选集](../../../../frontend/core/query/mutation/article/schema.ts)、[结果类型与归一化](../../../../frontend/core/query/mutation/article/result.ts)、乐观更新与回滚、列表和详情缓存、账号隔离以及回执恢复。[点赞协调](../../../../frontend/core/query/mutation/article/upvote.ts)使用私人版本保存已确认状态。[本地回执](../../../../frontend/core/query/mutation/articleReceipt.ts)把缺失的 viewerEmotion 写成 null，覆盖时收藏有空值保护，表情会被清空。缩减私人选集前必须区分缺失与明确清空。[回执清理](../../../../frontend/core/hooks/useArticleStates/shared.ts)要求公共和私人版本都追平回执版本，另有 TTL。测试乱序响应、等版本冲突、操作失败、刷新恢复、账号切换和冷缓存。

## B5～B6 推广边界

| 批次 | 入口                       | 独立核对                                                                                 |
| ---- | -------------------------- | ---------------------------------------------------------------------------------------- |
| B5   | Blog、Changelog 点赞与撤赞 | 普通 Post 有专用 Gate 查询，其他目标走通用事务准入，分别归因。                           |
| B5   | 收藏与取消收藏             | 本人关系、收藏关联数据、账号隔离和统一互动版本。                                         |
| B5   | 添加与取消表情             | 多行 EmotionInfo、本人表情、公共聚合及 ReactionInfo 版本推进。                           |
| B6   | 共享 Doc                   | 访问社区的 Binding、权限、本地编号及各社区缓存失效。                                     |
| B6   | 评论点赞、撤赞和表情       | 父文章准入、评论状态、回复列表、成员预览。保留 Comments.InteractionResponse 的组装职责。 |

每类分别测首次、无变化、重放和关联读取。只推广已经证明可复用的身份、确认与版本规则。

## B7 整体验收与预算

每批执行对应检查，B7 按以下口径分别对照。B4 若改变合同，另建选集与返回规模基线，不把跨合同差值混入原 SQL delta。

| 对照     | 固定条件                                                     | 记录指标                                                                      |
| -------- | ------------------------------------------------------------ | ----------------------------------------------------------------------------- |
| 后端实现 | 相同身份、夹具、GraphQL 选集与返回规模                       | SQL 来源和次数、数据库与事务耗时、请求延迟                                    |
| 产品操作 | 相同用户动作、数据规模与最终可观察结果，允许选集和响应体变化 | Mutation SQL 与耗时、响应字节数、补读请求及 SQL、页面稳定时间、最终缓存与展示 |
| 热点并发 | 相同并发模型、目标分布、队列和监测条件                       | 成功率、吞吐、尾延迟、锁等待、后台积压及追平                                  |

保留基线、改后数据和未覆盖条件，分别报告前台收益与后台成本。

- **正确性。** 在[现有 GraphQL 用例](../../../../backend/api/test/groupher_server_web/mutation/cms/upvotes/post_upvote_test.exs)和四个首次、重放性能场景上补新 ID 重复操作、交错重放、其他用户并发以及已有收藏和表情。核对命令字段、两类版本、本人状态和独立读回。验证无变化与重放不重复写事实、Analysis、Outbox 或成就，参考[交付测试](../../../../backend/api/test/groupher_server/cms/interactions/post_upvote_delivery_test.exs)和[时钟测试](../../../../backend/api/test/groupher_server/cms/interactions/post_upvote_clock_test.exs)。
- **锁与吞吐。** 同条件交错运行分散文章、同一热门 Post、同一用户交错命令。记录成功率、吞吐、GraphQL p50/p95/p99、连接等待、数据库执行、取锁等待、持锁至提交及响应组装。保留计数行加锁前准备 Analysis 上下文的顺序。事务内含两次超时设置、回执、日志和可靠交付意图。把提交后读取搬到持锁期间可能降低热点吞吐。
- **完整点击。** 分别量化 Mutation 确认和页面稳定所需时间。统计缓存失效补读、[成员预览直读](../../../../frontend/core/query/memberPreview.ts)及 pending 重试。预览首次申请有 250 ms 合批窗口，预览版本与互动版本独立。记录后台实际执行次数、失败重试、乱序、积压和停写追平，核对头像、Ticket 及成就。有效点赞随后被撤销时仍按点赞时作者记一次成就，头像与 Ticket 以当前事实为准。
- **Ticket Feedback。** [articleStatsCache.apply](../../../../frontend/core/query/articleStats.ts) 处理 Post 时按返回社区触发 Ticket Feedback 查询失效。分别测无匹配查询、仅有非活跃缓存、存在活跃查询的页面。按 Mutation、ArticleStats 补读、InteractionState 补读、MemberPreview 及其重试、Ticket Feedback 和其他实际请求分组，分别统计失效次数、网络请求数和后端 SQL。一次失效不一定产生请求。后台 Ticket 投影另计。若 B4 绕过原 apply，验证仍能使正确社区的反馈数据失效并追平。
- **预算。** 先用 report + delta 检查相同身份、夹具、选集和返回规模下的差异。新增场景登记到 Registry。多轮结果可比且正确性通过后再确定严格预算。若 SQL 减少但延迟、锁等待、补读或后台积压恶化，定位具体阶段再决定是否保留改动。
