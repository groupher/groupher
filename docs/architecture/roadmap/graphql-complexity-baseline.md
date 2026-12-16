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

同一操作集在 Batch E 后回放全部成功。验收新增 Assets Hub 的四个真实操作后，最终严格回放通过 432 个场景，其中普通入口 425、API 2、MCP 5。普通入口最高为 `TicketKanbanInternal` 的 26,821 分和 298 Token，缺省、显式 20 和 Dash SSR 输入三种场景相同。Dash SSR 和浏览器的首屏三列请求均使用共享的 `defaultSize: 20`。后续列分页使用单列 Ticket 查询。API/MCP 最高分仍为 40/16，IDE 两种 Introspection 分别为 181/179。[Dash SSR 查询](../../../frontend/dash/src/query/queries.ts) · [Kanban 浏览器调用](../../../frontend/core/hooks/useKanbanTickets/index.ts) · [分页默认](../../../packages/contracts/fixtures/pagination-default-v1.json)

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
