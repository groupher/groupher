# GraphQL 复杂度回放与分页基线

本页记录[方案 A](graphql-execution-and-pagination-cost.md)的 Batch D。Git 基线为 `bce3bbf10`，回放使用 Batch A 验收后的 Absinthe 1.14.2 和分页回调迁移前的 Schema。普通入口的 Token 计数使用 Absinthe Lexer。

`pnpm report:graphql-complexity` 输出 JSON Lines，每行给出入口、样本、来源、变量场景、分数、Token 和当前上限，末行汇总统计。前端生成产物须先通过 GraphQL codegen 生成。工具按实际 HTTP 文档阶段处理变量、`operationName` 和 OneOf。原生复杂度阶段之后仅保留错误格式化，业务 Resolver 不会执行。[回放实现](../../../backend/api/lib/groupher_server_web/graphql/complexity_replay.ex) · [样本收集](../../../contracts/graphql/scripts/graphql-complexity.mjs)

| 入口         | 操作数 | 场景数 | 计分失败 | 最高分场景                        | 最高 Token 场景  |
| ------------ | -----: | -----: | -------: | --------------------------------- | ---------------- |
| /graphql     |    359 |    421 |        0 | 8921，`PagedTicketsInternal` 缺省 | 310，`Community` |
| /api/graphql |      2 |      2 |        0 | 40，`AnalysisTrendsOverview`      | 87，同场景       |
| /mcp/graphql |      5 |      5 |        0 | 16，`McpAnalysisTrendPages`       | 58，同场景       |

普通入口抽样覆盖 SDK、生成文档以及 Community、Dash、Apply、Auth、Assets Hub、Import、Press 的实际查询。变量使用可按 Schema 转换的测试输入，分页专项使用字面量和显式变量验证。开发专用 Seed 的独立 Schema 有自己的入口和验收，普通 SDK 操作仍计入本回放。API 当前唯一开放根字段为 `analysisTrendsOverview`，两种选择集均通过。MCP 五个固定文档直接使用运行时登记的源。仓库外请求形状和选集仍需生产环境证据。

真实 Playground Introspection 为 181 分、150 Token，去掉 subscriptionType 的回退文档为 179 分、146 Token。两条文档摘自固定版本工具的运行时包。[Playground 1.2.0](https://www.npmjs.com/package/@absinthe/graphql-playground/v/1.2.0) · [回放文档](../../../contracts/graphql/fixtures/playground-introspection.gql)

## PagiInput 字段路径

迁移前 SDL 有 59 个分页字段，`RootQueryType` 56 个，其余 3 个为对象字段。经生成宏展开的字段通过正常 Schema 入口计入。动态覆盖检查以当前编译后的 Schema 为准。[SDL](../../../backend/api/schema.graphql) · [分页指南](../pagination.md)

| 所属路径            | 字段                                                                                                                                                                                                                                   | 分页执行路径                                                                                                                     |
| ------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------- |
| Accounts 会话与账户 | `browserSessions`、`pagedUsers`、`subscribedCommunities`、`administeredCommunities`                                                                                                                                                    | Sessions / Profiles → 页查询。已用 `subscribedCommunities` 的 Offset 与 Cursor 分别回放                                          |
| Accounts 邮箱       | `pagedMentions`、`pagedNotifications`                                                                                                                                                                                                  | Mailbox → 规范化 Pagi → 邮箱列表                                                                                                 |
| Accounts 关系       | `pagedFollowers`、`pagedFollowings`、`pagedUpvotedArticles`、`pagedCollectFolders`、`pagedCollectedArticles`                                                                                                                           | Relationships → 规范化 Pagi → 社交与收藏列表                                                                                     |
| Accounts 发表       | `pagedPublishedComments`、`pagedPublishedPosts`、`pagedPublishedBlogs`、`pagedPublishedChangelogs`、`pagedPublishedDocs`                                                                                                               | Profiles → 发表查询。四个文章列表由 `published_article_queries` 生成                                                             |
| CMS 管理者与合著    | `pagedCommunityAdmins`、`pagedCommunityAdminMembers`、`pagedCommunityAdminRequests`、`pagedArticleCoAuthors`、`pagedArticleCoAuthorRequests`                                                                                           | CommunityAdmins / ArticleCoAuthors → 对应目录、成员或请求列表                                                                    |
| CMS 回收站与活动    | `communityArticleTrashItems`、`articleLogs`、`articleInteractionMembers`、`communityActivity`、`trashedArticles`                                                                                                                       | CommunityTrash / Activity / Analysis / Articles → 对应记录页                                                                     |
| CMS 社区与资源      | `pagedCommunityApplications`、`pagedCommunityAssets`、`communityAssetRefs`、`pagedCommunities`、`pagedCommunitySubscribers`                                                                                                            | CommunityApplications / Assets / Communities → 对应队列、资源引用或成员页                                                        |
| CMS 评论和引用关系  | `commentPage`、`pagedCommentsParticipants`、`commentReplyPage`、`mentions`、`mentionedBy`                                                                                                                                              | 评论主列表与回复由 `PagiMode.for_community/2` 解析模式与 revision。参与者和引用各走自己的分页投影                                |
| CMS Ticket          | `ticketTimeline`、`ticketFeedbackSources`、`ticketFeedbackParticipants`、`ticketFeedbackParticipantSources`、`ticketFeedbackSourceTickets`、`ticketKanban`、`ticketKanbanInternal`、`ticketPage`、`ticketPageInternal`、`ticketSearch` | Tickets → 时间线、反馈投影或 Ticket Query。普通 Ticket Query 的 `offset_position/1` 使用大小 20，Kanban 对三个状态各分页         |
| CMS 文章与搜索      | `postPage`、`changelogPage`、`blogPage`、`docPage`、`searchArtiments`                                                                                                                                                                  | 文章分页由 Articles.Pagination 解析模式与 revision，搜索使用独立 Search 分页                                                     |
| CMS 互动            | `upvotedUsers`、`collectedUsers`                                                                                                                                                                                                       | `article_reacted_users_query` 生成 → Interactions → 对应用户列表                                                                 |
| AlertWall           | `myReports`、`alertItems`、`alertItemReports`                                                                                                                                                                                          | AlertWall → 有限窗口查询。整个 `pagi` 缺省时大小 50，分支存在但未给大小时复用平台默认 20                                         |
| 对象字段            | `CommunityApplication.events`、`CommunityDocTreeTrashItem.pagedMembers`、`Ticket.activity`                                                                                                                                             | 申请事件页、回收站子树成员页、Ticket 内部活动页。公开 Ticket 的 activity 返回空值，真实 SQL 验证使用内部 Ticket 列表和已授权用户 |

`Pagi.Params.from_input/2` 将省略整个参数或显式 null 保留为 nil，由实际配置验证生成首批位置。分支存在但省略 size/first 时使用执行路径传入的默认值。平台 ORM 配置、Dashboard 社区模式和 Ticket 的 offset 路径均可从代码确认默认大小 20。Dashboard 的存储模式和 revision 决定 API 形状与游标上下文，大小由平台固定。[Pagi.Params](../../../backend/api/lib/groupher_server/pagi/params.ex) · [ORM Config](../../../backend/api/lib/helper/orm/pagi/config.ex) · [PagiMode](../../../backend/api/lib/groupher_server/cms/dashboard/pagi_mode.ex) · [Ticket Query](../../../backend/api/lib/groupher_server/cms/tickets/query.ex)

## 隔离数据库观测

使用真实 Phoenix 路由和隔离夹具，包含一个已发布 Ticket、一个已订阅社区以及可读取内部 Ticket 的用户。每项先预热一次，再采集调用进程与关联 Ecto 调用者的 SQL。 [测量测试](../../../backend/api/test/groupher_server_web/query/cms/tickets_test.exs)

| 场景                         | 分数，迁移前 → 后 | 请求 SQL，迁移前 → 后 | 请求耗时，迁移前 → 后 | 离线分析耗时，迁移前 → 后 |
| ---------------------------- | ----------------: | --------------------: | --------------------: | ------------------------: |
| 订阅社区 Offset 20           |            5 → 81 |                 2 → 2 |    112.476 → 1.992 ms |          0.469 → 0.453 ms |
| 订阅社区 Cursor 20           |            5 → 81 |                 1 → 1 |      8.806 → 1.063 ms |          0.390 → 0.353 ms |
| 内部 Ticket 20 × activity 10 |         641 → 641 |               37 → 37 |   35.538 → 183.694 ms |          0.519 → 0.430 ms |
| Kanban 单列，Offset 20       |           6 → 101 |               17 → 17 |   95.783 → 102.412 ms |          0.394 → 0.399 ms |
| Kanban 三列，Offset 20       |          16 → 301 |               17 → 17 |     8.354 → 17.597 ms |          0.462 → 3.135 ms |

五组迁移前后离线分析均为零 SQL。启用最终预算后，专项测试通过 1 项，耗时 2.0 秒。此处记录同一夹具的 SQL 和单次耗时，耗时波动仍需重复采样归因。

Kanban 单列和三列都触发三次状态分页，17 次 SQL 的观测与执行路径一致。整理候选结果时，应同时对照固定 SQL 成本和选择集分数，避免把分数当作对 SQL 次数的线性估算。[Ticket Query](../../../backend/api/lib/groupher_server/cms/tickets/query.ex)

## 计分迁移结果

同一操作集在 Batch E 后回放全部成功。验收新增 Assets Hub 的四个真实操作后，首次交付严格回放通过 432 个场景，其中普通入口 425、API 2、MCP 5。普通入口最高为 `TicketKanbanInternal` 的 26,821 分和 298 Token，缺省、显式 20 和 Dash SSR 输入三种场景相同。Dash SSR 和浏览器的首屏三列请求均使用共享的 `defaultSize: 20`。后续列分页使用单列 Ticket 查询。API/MCP 最高分仍为 40/16，IDE 两种 Introspection 分别为 181/179。[Dash SSR 查询](../../../frontend/dash/src/query/queries.ts) · [Kanban 浏览器调用](../../../frontend/core/hooks/useKanbanTickets/index.ts) · [分页默认](../../../packages/contracts/fixtures/pagination-default-v1.json)

离线对照在独立的 Mix 进程内只把通用回调的缺省大小从 20 改为平台硬上限 100，保留 Ticket 与 AlertWall 的静态策略。原生分析器在相同样本上给出的结果如下。

| 缺省分页场景         | 通用默认 20 | 通用默认 100 |
| -------------------- | ----------: | -----------: |
| 订阅社区             |          81 |          401 |
| PagedComments        |       8,021 |       40,101 |
| 社区申请嵌套事件     |         441 |       10,201 |
| Docs 回收站嵌套成员  |         441 |       10,201 |
| TicketKanbanInternal |      26,821 |       26,821 |
| AlertWall 我的举报   |          51 |           51 |

采用已核对的默认大小可显著减小缺省请求高估。显式合法大小仍以请求输入计分，未知或非法大小按平台上限估算。离线回放结果与 SQL 观测共同用于上限决策。

最终普通入口上限为 36,000 分和 2,048 Token。最高合法样本的复杂度余量为 9,179 分。编译后的分页覆盖检查通过 115 个字段，包含 59 个发布 SDL 字段和 56 个参与组装根查询的内部声明。临时负例分别验证了缺失 IDE 样本、未知字段导致无法分析，以及 544 Token 的请求达到 362,412 分时，严格回放返回失败。负例输入保存在测试进程之外，工作树没有这些改动。

## 独立评审修复与验收

以 `b01b34b21` 为复现基线。普通入口仍为 36,000 分和 2,048 Token，API、MCP 各为 3,000 分。此前的 432 个场景继续进入回放；复核增加了零子成本、真实页大小、预算边界和 SSR 配置变体。

| 样本                          | 页大小或模式                        |                         修复前分数 |                         修复后分数 | 修复后入口结果             |
| ----------------------------- | ----------------------------------- | ---------------------------------: | ---------------------------------: | -------------------------- |
| 内部 Kanban 仅选 `__typename` | Offset 1 / 20 / 100                 |                          1 / 1 / 1 |                       2 / 21 / 101 | 通过                       |
| 订阅社区仅选 `__typename`     | Offset 或 Cursor 1 / 20 / 100       |                          1 / 1 / 1 |                       2 / 21 / 101 | 通过                       |
| PagedComments                 | Offset 或 Cursor 20 / 89 / 90 / 100 |   8,021 / 35,690 / 36,091 / 40,101 |   8,021 / 35,690 / 36,091 / 40,101 | 前两项通过，后两项原生拒绝 |
| PagedTicketsInternal          | Offset 20 / 80 / 81 / 100           |   8,921 / 35,681 / 36,127 / 44,601 |   8,921 / 35,681 / 36,127 / 44,601 | 前两项通过，后两项原生拒绝 |
| TicketKanbanInternal          | Offset 20 / 26 / 27 / 100           | 26,821 / 34,867 / 36,208 / 134,101 | 26,821 / 34,867 / 36,208 / 134,101 | 前两项通过，后两项原生拒绝 |
| TicketSearch                  | Offset 20 / 80 / 81 / 100           |   8,921 / 35,681 / 36,127 / 44,601 |   8,921 / 35,681 / 36,127 / 44,601 | 前两项通过，后两项原生拒绝 |

内部 Kanban 的三个 `__typename` 请求各执行 33 条 SQL，返回 `TicketKanbanColumns`，证明父 Resolver 仍执行三列分页。对应离线计分均为 0 条 SQL。请求单次耗时分别为 13.049、8.830 和 8.261 ms。五个 100 条边界场景使用真实生成文档经过 Phoenix Endpoint 获得 HTTP 200 及原生复杂度错误，无业务数据、无请求进程 SQL。内部 Ticket 嵌套样本保持 641 分和 37 条 SQL。 [SQL 夹具与观测](../../../backend/api/test/groupher_server_web/query/cms/tickets_test.exs)

正式调用分别核对评论分页配置、Ticket Case 列表、看板首屏与列续页，以及 Ticket 搜索。评论和看板首屏取固定平台默认大小，Case 列表显式用 20，Ticket 搜索缺省由 Ticket 查询提供 20。SDK 的具名操作未包含上述四个文档。真实请求 100 条的 `TicketAssigneeCandidates` 和 `TicketTimelinePage` 分别以 401、1,501 分通过。100 条的大选集仍可由 GraphQL 参数表达，仓库外调用及部署覆盖值继续作为发布待验项。 [评论构造](../../../frontend/core/query/commentPage.ts) · [Ticket 浏览器查询](../../../frontend/core/query/ticket.ts) · [看板续页](../../../frontend/core/hooks/useKanbanTickets/index.ts) · [时间线](../../../frontend/core/unit/KanbanThread/Timeline/useTimelinePage.ts)

Dash 与 Community 看板的首屏请求以及回放使用同一个 Offset 构造函数，Community 文章继续使用共同的 Offset/Cursor 构造。新增大小 17、revision 7 的调用方合同测试和回放样本，另覆盖 Community 文章 Cursor 的真实变量形状。 [分页变量构造](../../../frontend/core/lib/pagination/params.ts) · [Dash 测试](../../../frontend/dash/src/query/queries.test.ts) · [Community 测试](../../../frontend/community/src/query/queries.test.ts)

| 入口 | 通过 | 原生预期拒绝 | 意外失败 / 缺失 | 通过峰值（分数 / 最高 Token） | 拒绝峰值（分数 / 最高 Token） |
| ---- | ---: | -----------: | --------------: | ----------------------------: | ----------------------------: |
| 普通 |  450 |           10 |           0 / 0 |                  35,690 / 310 |                 134,101 / 298 |
| API  |    2 |            0 |           0 / 0 |                       40 / 87 |                             — |
| MCP  |    5 |            0 |           0 / 0 |                       16 / 58 |                             — |

严格检查共验证 467 个场景。修复前从提交基线移除 `RefreshBrowserSession` 后，严格检查以状态 0 通过剩余的 431 个场景。内部操作清单现按来源和操作名独立必查；负例从传给 Mix 的样本中移除 `RefreshBrowserSession`，同文件其他操作仍在，真实严格命令以状态 1 退出并打印来源和操作名。大页预算边界独立声明在样本清单中，移除 `TicketSearch` 的 81 条 Offset 拒绝样本或改变声明的预期也会失败。另一个负例验证意外放行、字段校验错误均不能满足预期复杂度拒绝。三项负例进入 GraphQL Contract CI。 [内部操作清单](../../../contracts/graphql/fixtures/required-internal-operations.json) · [预算边界清单](../../../contracts/graphql/fixtures/pagination-budget-boundaries.json) · [CI 负例](../../../contracts/graphql/scripts/graphql-complexity.test.mjs)

### 复评后的样本完整性加固

严格回放逐项核对分页样本的操作名、场景、来源类别、实际分页输入和预期结果。必测清单包含两个真实 100 条调用、零子成本的缺省与显式分页场景，以及两条 Community SSR Cursor 操作。零子成本样本还必须提供清单要求的固定分数，由原生回放复核。

复评基线漏掉整个场景组时仍可通过，边界标签为 81 条且实际发送 100 条也会通过。新增永久负例分别删去必测场景组、修改仍超预算的 Offset `size` 和 Cursor `first`，两组均以状态 1 退出。正常回放仍覆盖 467 项，分数、Token 和预算沿用上表。 [必测分页样本](../../../contracts/graphql/fixtures/required-pagination-samples.json) · [CI 回放负例](../../../contracts/graphql/scripts/graphql-complexity.test.mjs)

## 发布后收口实测

凭据列表的独立 `OffsetPagiInput` 已纳入编译覆盖检查。由于该字段既在内部查询类型声明，又组装进入公开根查询，覆盖计数从 115 增至 117，公开分页字段从 59 增至 60。SDL 合同保持不变。执行和计分共享同一个页大小处理函数，缺省 20，显式大小限制到 1–100。

| 凭据列表样本            | 1 条 | 20 条 | 100 条 |
| ----------------------- | ---: | ----: | -----: |
| `entries { id }` 修复前 |    3 |     3 |      3 |
| `entries { id }` 修复后 |    3 |    41 |    201 |
| 仅元数据或 `__typename` |    2 |    21 |    101 |
| Dash 实际选集           |   28 |   541 |  2,701 |

分析阶段 SQL 为 0。隔离夹具中各页大小的 HTTP 请求修复前后均为 6 条 SQL，涉及用户、浏览器会话、管理员、两次凭据查询和社区。20 条样本的单次 SQL 合计耗时由 2.496 ms 到 0.909 ms，该观测仅用于核对查询范围。

严格回放新增三条 Dash 独立 Offset 场景，总计 470 条，460 成功、10 项复杂度预期拒绝、0 意外失败。普通正式调用峰值 26,821，边界通过峰值 35,690，最高 310 Token。API Token 峰值 40，MCP 峰值 16。严格回放永久负例同时核对独立 Offset 必测场景与实际页大小。 [凭据分页测试](../../../backend/api/test/groupher_server_web/credentials_test.exs) · [回放清单](../../../contracts/graphql/fixtures/required-pagination-samples.json)
