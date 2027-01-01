# Search

> 状态：current

社区搜索框通过 [SearchOwnedArticles](../../../frontend/core/schemas/pages/search.ts) 查询已接管文章索引，按账号、社区、线程和关键词隔离分页缓存。前端沿当前绑定的社区 slug、线程及站内编号跳转，显示本次回读的票数和评论数。搜索来源未启用或索引暂停时显示不可用。现行入口由 CMS、Accounts 和 Monitor 各自提供。[顶层 Search](../../../backend/api/lib/groupher_server/search.ex) 提供查询、注册、执行和分页准备。S3 在独立测试入口验证真实用户、社区、日志与结构化内容检索。当前授权和接管边界见[顶层 Search 与产品入口](roadmap/search-context.md)和[跨模块任务与验收](../../migrations/frontdesk-project-search.md)。

[CMS 结构化查询回归](../../../backend/api/test/groupher_server/search/structured_test.exs)通过 `Search.run` 和 `Search.suggest` 验证当前搜索能力、绑定以及票数条件。索引全文仍需 S2.4 与 S4.1：S1 实验表可执行真实 PostgreSQL 词检索，CMS 当前注册的 Artiment 资源仅支持结构化查询。

GraphQL 从 [Search resolver](../../../backend/api/lib/groupher_server_web/resolvers/cms/search.ex) 调用 `CMS.search_communities` 或 `CMS.search_artiments`，内容搜索接收 query 与分页参数。修改结果时核对 [GraphQL 查询测试](../../../backend/api/test/groupher_server_web/query/cms/search_test.exs)，修改索引更新时核对 [Outbox 测试](../../../backend/api/test/groupher_server/cms/search_artiments/outbox_test.exs)。

- [`roadmap/artiments-refactor.md`](roadmap/artiments-refactor.md)：Artiment 搜索链路重构方案。

- [Article 公开正文 R3](../../migrations/article-public-body-r3.md)：Indexer 沿 Gate / FrontDesk 读取 PublicBody；Article 容量统计不扫描历史正文。Comment 容量的旧查询缺口也记录在该文档中。

## S0.1 入口盘点

基线 `fbffa5c2c`。逐项核对 GraphQL、手写选集、领域实现及任务。当前查询和[目标排名](roadmap/query-contract.md#排名与统计回读)分开验收。

| 入口及可信身份                               | 现行查询与去向                                                                                                                                                                                                                                                                                                                   | 调用方选集                                                                                                                                                                                                                                                               |
| -------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| searchArtiments，匿名可用，resolver 忽略身份 | CMS → SearchArtiments.Query → 平台。必填非空 text，scope 限 communityRef、articleId，filters 限 types、threads、authorRefs、locales，relevance、可选高亮。Window 默认 Offset 20，支持 Cursor，单页最多 100，窗口 1000。直接返回平台命中，缺少逐条 Gate 和版本确认                                                                | [测试选集](../../../backend/api/test/helper/schema/article.ex) 取 Article 的 ref、类型、标题、社区、线程、文章 ID、快照、定位、高亮和两类 pageInfo。现有[测试](../../../backend/api/test/groupher_server_web/query/cms/search_test.exs)依赖 totalCount，S4.2 改验 Cursor |
| searchCommunities，匿名或当前 viewer         | [CMS](../../../backend/api/lib/groupher_server/cms/search/community.ex) 用 Gate 公开范围，title、slug、aka 中段匹配，可选分类 slug，去重后 ID 降序取 15。viewer 影响订阅标记                                                                                                                                                     | [测试选集](../../../backend/api/test/helper/schema/community.ex) 取 slug、title                                                                                                                                                                                          |
| searchUsers，匿名可用                        | [Accounts](../../../backend/api/lib/groupher_server/accounts/search/user.ex) 用 login、nickname 中段匹配，ID 降序取 15。当前无社区或提及资格过滤                                                                                                                                                                                 | [测试选集](../../../backend/api/test/helper/schema/account.ex) 取 login、nickname。[Comments](../../../frontend/core/unit/Comments/useLogic/useQuery.ts) 调用已注释                                                                                                      |
| adminCandidates，登录且有社区管理权          | [CMS](../../../backend/api/lib/groupher_server/cms/communities/admins/query.ex) 先排除本社区管理员和待处理申请主体，再匹配 login、nickname，ID 降序取 15                                                                                                                                                                         | [Dash](../../../frontend/core/unit/DsbThread/logic/useAdmins.ts) 传社区引用和 trim 后的 name，[选集](../../../frontend/core/schemas/pages/user.fragments.ts) 取 login、nickname、avatar、bio、shortbio                                                                   |
| ticketSearch，登录且通过社区内部 Gate        | [CMS Tickets](../../../backend/api/lib/groupher_server/cms/tickets/query.ex) 匹配草稿标题前缀，无草稿时查快照。正整数可匹配站内编号并优先排序，按标题和文章 ID 决胜，可按类型筛选。Offset 20，上限 100，单独计数                                                                                                                 | [TicketWorkbench 和 TicketActionsModal](../../../frontend/core/query/ticket.ts) 按账号、社区、类型及词缓存，省略分页。[选集](../../../frontend/core/schemas/pages/ticket.ts) 取 TicketFields 和 pageInfo，包括内部草稿、公开内容、状态、版本和反馈统计                   |
| defaultCommunitySuggestions，匿名            | [Accounts](../../../backend/api/lib/groupher_server/accounts/profiles/list.ex) 取公开 pl 分类，排除 Home，按创建时间和 ID 降序限 20，另查公开 Home 并追加                                                                                                                                                                        | [测试选集](../../../backend/api/test/helper/schema/account.ex) 取 title、slug。无关键词或分页，归 Q0 的推荐路径                                                                                                                                                          |
| pagedCommunityLogs，社区授权                 | CMS 入口交 Monitor 读取。平台与社区分别核验 Passport，按 login 检索要求额外权限。记录读取审计                                                                                                                                                                                                                                    | [Dash 和 Workspace](../../../frontend/core/schemas/pages/logger.ts) 取事件、时间、组件、级别、结果、请求和操作标识、任务、尝试、阶段、耗时、错误、保留时间、分组和续页                                                                                                   |
| pagedPlatformLogs，平台授权                  | [Monitor](../../../backend/api/lib/groupher_server_web/resolvers/monitor/logs.ex) 用全局 Passport。两种日志列表共用[筛选](../../../backend/api/lib/groupher_server_web/schema/cms/logs.ex)和[工作流](../../../backend/api/lib/groupher_server/monitor/logs/workflow.ex)，按 occurred_at、event_id 降序，固定 Cursor 50，预读一条 | [Workspace](../../../frontend/workspace/src/features/monitor/queries.ts) 取分组、事件和社区标识、时间、事件、组件、级别、结果、错误、请求标识及续页                                                                                                                      |

前三个搜索字段在 frontend 手写调用中未发现运行中的请求。三种选择器均无分页和总数。当前 ILIKE 中的 % 和 _ 可作通配符，Q4 要验证字面量匹配及空词。Ticket 内部搜索保留原入口，未经 CMS 声明禁止进入公开索引。日志只接受已声明的事件、时间、登录名、Ticket、组件、级别、请求、操作和任务条件，统计、详情和发现各有独立入口。

## 同步与切换边界

- [运行配置](../../../backend/api/config/runtime.exs) 默认 Algolia，SEARCH_ARTIMENTS_ENABLED 关闭时返回禁用错误，写入由 Disabled 确认。生产使用 ObanQueue，search 队列并发配置为 5。[测试](../../../backend/api/config/test.exs) 使用本地平台和队列替身。索引默认 groupher_artiments_v1，正文上限 7000 字节。配置代码声明 title、plainText 召回和六个过滤字段，customRanking 依次使用 contentAuthorityWeight、upvotesCount、commentsCount、repliesCount。需在交接前核实实际设置。
- [Article Outbox](../../../backend/api/lib/groupher_server/cms/outbox/workflow/article.ex) 经 CMSOutboxSearch 执行 article.search_sync，按整篇或绑定同步。[Indexer](../../../backend/api/lib/groupher_server/cms/search_artiments/indexer.ex) 读取当前公开快照，按 thread、文章 ID、社区 slug 建键，删除覆盖基础键和绑定键。移动、回收及恢复也可经 SearchIndex 入队。永久删除先登记键和删除投递。reindex 以 500 条分批重建 Article，只有指定 --configure 才提交设置。
- [投影](../../../backend/api/lib/groupher_server/cms/search_artiments/projection/article.ex) 读取标题、正文、摘要、定位、作者、语言、时间和文章统计。序列化支持评论类型和回复数，但当前 Indexer 只重建 Article。[Comment 工作流](../../../backend/api/lib/groupher_server/cms/outbox/workflow/comment.ex) 在计数变化及删除时刷新父文指标。[Interaction 发布](../../../backend/api/lib/groupher_server/cms/interactions/consumers/publications.ex) 处理点赞指标和可靠删除。目标逐字段动作见[字段矩阵](roadmap/execution-and-indexing.md#索引字段依赖)。
- 目标由 CMS 负责内容和社区，Accounts 负责用户，Monitor 独立处理日志。管理员候选保留管理权限和排除条件。禁止公开日志、外部候选列表、未授权资源、未声明字段、全文热度排序和跨来源统一分页。首批只提供内部分页准备，现役入口和刷新持续服务至联合切换。

## 源数据容量

运行 `mix search_artiments.capacity` 查看 Article 和 Comment 的记录数与正文大小。Comment 的总数覆盖全部评论。可搜索评论统计只纳入拥有正文且生命周期为 `visible` 的行，并排除未解除的全局审核限制和 Doc 任一当前绑定社区的审核限制。Article 正文大小按公开纯文本的字节计算，Comment 正文大小按原始 JSON 的字节计算。[查询实现](../../../backend/api/lib/groupher_server/cms/search_artiments/capacity.ex) · [回归用例](../../../backend/api/test/groupher_server/cms/comments/review_blocks_test.exs)

## PostgreSQL 索引停机重建

`mix search.rebuild --offline` 重建隔离的 PostgreSQL `search.documents`。执行前停止目标库上的 CMS 应用写入和后台任务，并确认绑定实例和权威修订已完整写入。命令从 `backend/api` 运行，只启动数据库连接；`--offline` 是执行者对停写的确认。现役 Algolia 入口仍按上节运行。

[重建事务](../../../backend/api/lib/groupher_server/search/rebuild.ex) 独占索引状态，清除活动文档，沿 [CMS 来源](../../../backend/api/lib/groupher_server/cms/search_artiments/rebuild_source.ex) 分批枚举、重投并验证。保留撤回和终局行以及 CMS 权威修订。只有核验成功才提交新的 `rebuild_id`。失败后修正来源或等待持锁的增量事务结束，再从头执行同一命令；失败不会提交部分内容或更换标识。

重建以停写为前提，每批仍核对原绑定、来源修订和内容，但不获取增量路径的逐资源事务锁，避免锁数随重建文档数累积。

按[停机重建对照](roadmap/execution-and-indexing.md#停机重建)复验独立夹具、增量与重建结果。当前仍需 S2.3 在正式来源事务完成接线与验收后，才能对正式索引执行全量重建。

## S4.1 隔离候选确认

[隔离入口](../../../backend/api/test/groupher_server/search/stale_index_test.exs)在测试注册表中把 S1 PostgreSQL 召回接到 `Search.run/3` 和 `Search.suggest/2`。候选只携带完整键及索引快照 ID；[CMS 确认](../../../backend/api/lib/groupher_server/cms/search_artiments/structured.ex)复用结构检索的公开 Gate、绑定和显式筛选，在同一查询读取当前公开选版及模块开关。选版过期、绑定关闭或当前读者无权时，两个入口都不交付该候选。确认不把顶层关键词重新编译进 CMS SQL。

隔离夹具在真实发布事务中显式登记 S2.3 修订，冻结索引并验证 T1 后的旧候选，再显式消费修订验证 T2。正式来源尚未把修订登记、EventHub 幂等领取和消费恢复接成一条链路，本验收不代表正式队列停消费与追平。该早期演练只覆盖 Article（含 Doc）的公开读取。受控 GraphQL 文章与评论的当前合同和隔离验收见下文；生产切换仍待验收。

## S2.3 隔离 EventHub 接收

[Post 隔离联验](../../../backend/api/test/groupher_server/search/event_hub_index_test.exs)用独立声明在来源事务内登记修订和事件。交接后，EventHub 真实领取、执行及确认工作。暂停期间只登记工作，不消费；恢复后读取当前公开选版。事件不携带正文。[接收器](../../../backend/api/lib/groupher_server/cms/search_artiments/revision_projection.ex)在领取事务内核对三维修订，权威来源已推进时不使用旧事件写索引；关闭实例使用终局证据。

此切片不登记默认生产监听器。正式事务接线、范围批次、公平调度、超时恢复和来源覆盖仍需按[跨计划依赖表](../../migrations/interaction-search-eventhub.md)验收。S4.2、E7.3 冲突索引写权和 B4 保留联合切换门槛。

活动修订接收先取 CMS 来源锁，再尝试共享索引状态锁；离线重建独占索引状态，按停写约定校验来源，不获取逐资源事务锁。隔离用例用实际 SQL 核对接收锁序，并确认已被替代的修订不写索引。

## S4.1 受控文章结果

`searchOwnedArticles` 在同一个 CMS 确认查询中核对 Gate、当前社区绑定和公开选版，并回读同版正文。结果包含定位、公开标题、实时统计、`digest` 及 `highlights`。正文最多回读 7,000 字符，摘要最多 180 字符。高亮按字面查询词返回标题或摘要中的文本段和匹配布尔值。前端按文本节点渲染，匹配样式由客户端组件处理。旧选版、撤权、模块下线和解绑镜像不返回片段。

`searchOwnedComments` 与文章入口共用受控索引注册、可信读取者、接管代次和重建版本检查。按社区及线程检索评论和回复，CMS 按当前 Gate、逻辑实例及正文版本/hash 确认轻量结果和路径。评论结果包含评论站内号及父文章路径。全文先按相关性降序（正文完整相等、包含原检索短语、分词匹配），同分按完整稳定键排序。旧游标、跨结果类型游标和暂停期间的查询都不会交付结果。

前端检索面板、评论摘要和高亮、生产放行仍待验收。

## S4.2 文章联合候选

[联合切换与拆除](roadmap/ownership-cutover.md)记录正式放行条件、目标查询的权责和旧刷新拆除顺序。

[文章来源联验](../../../backend/api/test/groupher_server/search/source_joint_test.exs)覆盖 Post、Blog、Changelog、Doc。启动时由 EventHub 统一装配，`event_hub_live_scopes` 默认空列表。隔离环境显式登记 `:search` 后，来源和 runner 共用 `EventHub.live_registry(:search)` 的启动快照，生产构建拒绝启用。创建和发布、评论创建编辑删除、镜像与迁移、撤回恢复及物理删除在原命令事务登记修订和来源事件。父文事件按原绑定分批展开评论，单页最多 100 键，后续页核对原事件及操作。关闭范围按历史键写终局。领取前暂停不改变索引，恢复后以当前证据交付。

审核决定和结果完成后登记最终状态。平台阻断推进父文，社区阻断仅推进对应绑定，评论审核推进评论修订。模块开关或社区公共可读状态变化只登记按线程区分的社区事件，[模块扫描](../../../backend/api/lib/groupher_server/cms/search_artiments/module_scan.ex)按原实例键每页最多处理 50 个绑定。领取时重验当前模块和实例，已被相反状态替代的旧页停止，最新事件重新覆盖范围。Doc 以工作区创建操作、原绑定、封存 Release 成员、发布活动及正文选版共同取证，清除前登记原实例终局。

[旧写入探针](../../../backend/api/test/groupher_server/search/legacy_cutover_test.exs)使用隔离平台记录实际旧 Outbox 写入。待处理工作阻止交接，排空并封闭平台后拒绝迟到的旧写入，随后由正式搜索监听器在隔离环境交付新文档。周期对账可重新登记已确认的统计交付，外部结果未决时拒绝封闭。隔离用例通过真实 Algolia 任务轮询路径和本地 Tesla 替身验证已受理但未发布的请求，旧侧进度与文档修订保持未确认。另用 51 篇 Post 复验社区模块停流后 50 加 1 的分页恢复和原事件重放。正式切换仍需冻结生产者、确认旧工作及外部结果、验证无旧任务再生，并完成 B4。

[索引写权](../../../backend/api/lib/groupher_server/search/index_ownership.ex)使用 `search.writer_state` 和 `search.external_attempts`。初始 `legacy` 明确登记旧入口。旧平台在初始状态和绑定后均先在写权共享锁内持久登记请求，再提交事务并请求供应商。绑定后只接受同一账号、索引和代次。请求保留操作号、子操作号、动作及摘要，任务号按供应商、账户、远端索引唯一。发送前独立提交 `unknown`。请求未知或原任务未确认时，绑定和冻结均被阻断。供应商受理后保存原任务号，同步入口等待发布，异步入口可通过 `Algolia.reconcile_task/1` 只读回查原任务。缺少原任务号时保持封闭。

冻结按写权、索引状态顺序加锁，阻断旧意图与周期再生。原代已登记但尚未开始的工作可继续排空。写权状态和来源装配不一致时，旧生产者返回错误。接管要求 `:search` 已装配，并逐项核对旧任务、外部请求、未派发来源和未完成监听工作。暂停时投影、重建与查询版本读取均拒绝。见[隔离写权用例](../../../backend/api/test/groupher_server/search/index_ownership_test.exs)。真实供应商和正式切换仍待联合验收。

显式注册 [Search.ArticleIndex](../../../backend/api/lib/groupher_server/search/article_index.ex) 可在隔离入口使用 [PG 文章召回](../../../backend/api/lib/groupher_server/search/pg_articles.ex)。候选仅提供完整键与公开选版，按相关性降序和稳定键升序续取。CMS 确认在公开范围内批量回读当次点赞和评论数。缺少统计来源或维修中拒绝交付，不能把缺证当零。全文排序不受计数变化影响，热门列表维持领域 SQL。

[Post 探针](../../../backend/api/test/groupher_server/search/stale_index_test.exs)复用真实发布、评论、点赞及统计发布，核对分页、建议、旧选版、撤权和统计缺证。此候选保留现役刷新及生产注册表。真实来源写入权、旧工作排空、周期对账和 B4 固定负载仍待联合验收。

## M1 Post 直接匹配

[`Search.match/3` 和 `Search.batch_match/3`](../../../backend/api/lib/groupher_server/search/match.ex)对一个明确的公开 Post 匹配。资源引用包含 `type: :article`、`thread: :post`、`article_id`、`community_ref`、逻辑 `scope_ref` 和期望的 `snapshot_id`。调用方使用可信 `%Search.Ctx{entry: :match, purpose: :subscription_match, communities: [community_ref]}`，绑定真实收件人 `actor` 和业务触发的 UTC `anchor`。批量最多 32 条，每项为 `%{key: key, query: query}`，也可提供各自可信的 `actor`、`anchor`。结果按唯一候选键返回；非法条件不连带其他条目。

| 当前直接字段     | 权威输入与复核凭据                                                      |
| ---------------- | ----------------------------------------------------------------------- |
| `type`、`thread` | 限定文章类型与 Post 线程，绑定完整资源键                                |
| `title`          | 当前公开快照，与结构检索共用标题谓词；凭据记录实际快照 ID               |
| `state`          | 当前 Article Lifecycle 状态、版本；独立于正文                           |
| `tag`            | 当前逻辑绑定下的权威标签关联和 slug；凭据记录排序后输入摘要，独立于正文 |

排序、未开放字段（包括票数）和跨社区条件均拒绝。CMS 在一个 SQL 快照中执行当前 Gate、核对绑定和模块，并评估显式条件；同收件人和锚点共享读取。命中与失配均带实际输入、候选键、条件摘要、收件人和锚点；已确认的历史公开快照返回 `superseded`，无法核实的目标快照返回 `not_ready`，无权目标不返回凭据。

[原生反例](../../../backend/api/test/groupher_server/search/match_direct_test.exs)覆盖同键结果、标签与状态单独变化、旧快照和未知版本、换绑和撤权。凭据只说明该次读取的匹配与授权；即使首尾同样命中，期间也可能撤下后重新加回标签。端点一致不能证明持续匹配或持续授权。09 话题订阅仍需按[匹配合同](roadmap/query-contract.md#单资源匹配)验证正式变化来源、触发覆盖和重试交接。

[全文话题](../../../backend/api/lib/groupher_server/search/topic_index.ex)使用非空 `query.text` 与 Post 类型、线程条件。原资源还须提供 `article_revision`、`binding_revision` 和 `resource_revision`。当前 Gate 通过后核对同实例在役索引的版本水位和原修订记录，读取不可变快照标题及正文，复用文章检索词法。已被覆盖的旧快照只接受类型和线程条件。缺原文、缺水位、索引停流或当前绑定失效时等待或拒绝。全文证据包含 `post-fulltext:1`、原版和当前快照标识、索引版本、水位和内容摘要。

[私有话题匹配](../../../backend/api/test/groupher_server/search/private_topic_test.exs)使用同一批量入口。资源附带 `community_id` 和原选版的 `private_boundary`，每名候选携带原 `member_id`。按收件人、成员实例和锚点分组，先验证原成员仍连续有效，再核对当前 Gate、绑定、原选版事件和三项修订。标题与全文只在原不可变快照上评估，结果返回前复核成员资格。凭据仅含真值与证据，`source: :private_snapshot` 的 `index_watermark` 表示已核验的原文章修订。私有正文与标题不进入公共索引，撤权或重入后旧成员实例失效。
