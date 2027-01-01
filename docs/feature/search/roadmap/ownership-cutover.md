# 搜索索引联合切换与拆除

本说明补充 [S4.2、E6.5 和 E7.3 的联合切换](../../../migrations/interaction-search-eventhub.md#search-联合切换)。搜索按产品决策 A 用相关性和完整键顺序召回，由 CMS 核对当前正文、权限和统计。热门列表及声明的统计过滤走领域 SQL。评论正文和父文章统计各有独立来源及验收条件。

## 写权操作

部署默认关闭搜索接管。显式配置 `EVENT_HUB_LIVE_SCOPES` 包含 `search`，设置 `SEARCH_ARTIMENTS_ENABLED=false`，提供原供应商的 `ALGOLIA_APPLICATION_ID`、`ALGOLIA_INDEX_NAME`、`SEARCH_WRITER_ENVIRONMENT` 与正整数 `SEARCH_WRITER_GENERATION`。缺少身份或旧入口仍启用时拒绝配置。

停写后在 `backend/api` 执行 `mix search.ownership status` 检查阻断项。每次只执行一项 `mix search.ownership ACTION --offline OPERATION_UUID`，用新操作 UUID，按输出的代次更新配置。初次登记 `bind`，冻结 `freeze`，排空并核对来源和索引后执行 `take-over`。未结请求保留原供应商任务凭据，禁止猜测成功。接管后用 `pause` 停流，恢复时用 `resume`。每次恢复重新核对原范围和当前授权。

## 隔离验收

接管和重建会检查整库待办及来源。普通 `mix test --exclude skip_ci` 会排除联合切换和[评论全量重建用例](../../../../backend/api/test/groupher_server/search/comment_index_test.exs)。本机全套验收还须在 `backend/api` 对单独的新测试库执行下面的命令。先按照[验收指南](../../../infra/tooling/validation.md)准备隔离环境，并将 `TEST_DB_NAME` 指向该次演练的专用库。[后端 CI](../../../../.github/workflows/backend-tests.yml) 第 7 片使用专用库 `groupher_server_search_cutover_test`，并核对两项用例均已通过。

```bash
export MIX_ENV=test
mix run --no-start -e 'true = Mix.env() == :test; cfg = GroupherServer.Repo.config(); true = cfg[:hostname] in ["localhost", "127.0.0.1"]; 5432 = cfg[:port]; expected = System.fetch_env!("TEST_DB_NAME"); true = String.ends_with?(expected, "_test"); ^expected = cfg[:database]'
mix test test/groupher_server/search/switch_proof_test.exs test/groupher_server/search/comment_index_test.exs --only search_cutover --exclude skip_ci --max-cases 1
```

[联合用例](../../../../backend/api/test/groupher_server/search/switch_proof_test.exs)使用发布命令、正式注册表、搜索 runner 和审核 handoff。对固定语料逐键核对四线程的公开选版、正文和绑定实例，比较增量投影与离线重建。切换前排查旧任务和新来源待办，切换后核对索引写入、全文查询、建议、统计回读及暂停恢复。旧供应商请求的绑定、冻结和失联恢复由[写权与旧端验收](../../../../backend/api/test/groupher_server/search/legacy_cutover_test.exs)补充。

当前 GraphQL [artiment 搜索入口](../../../../backend/api/lib/groupher_server_web/resolvers/cms/search.ex)继续走原平台。可信调用方用 [Search.OwnedArtiments](../../../../backend/api/lib/groupher_server/search/owned_artiments.ex) 显式执行文章全文查询及建议。该入口固定文章和评论共用的受控 provider，只接收全局搜索的服务端授权上下文。每次请求校验正式来源、已接管代次及可读重建版本，执行后复核同一版本。游标绑定代次和重建版本。评论正文参加来源和存储对账。评论全文入口只返回当前权限下的评论或回复定位。

GraphQL 的 `searchOwnedArticles` 是单社区文章全文入口。请求参数只包含检索条件和向前游标，身份取自服务端认证上下文，社区范围仍经 CMS 当次授权。接管缺证时返回错误。每条结果的 `id` 是数据库标识，`path` 由同一次 CMS 授权读取提供，包含社区 slug、文章线程和当前绑定的社区内编号，可直接作为四线程详情查询的 `ArticlePathInput`。全文查询继续按相关性和稳定键返回，实时票数与评论数单独回读。旧查询仅在旧代且新来源关闭时可用，查询前后核对同一写权。热门列表继续走领域 SQL。

前端 `SearchBox` 当前只发出打开搜索抽屉的事件。四线程详情页面已经使用 `ArticlePathInput`，受控搜索暂未接到前端检索面板。现有入口固定文章类型并按线程和社区筛选。摘要和高亮只使用同一次 CMS 授权确认的当前公开选版。高亮段返回纯文本和匹配标记，显示由客户端文本节点负责。

隔离演练可用 `Search.IndexOwnership.drain_status/0` 读取原代请求及整库待办的存在标记。每个标记由独立 SQL 语句读取，默认 READ COMMITTED 下各语句可见不同已提交状态，整份结果没有一致快照。切换仍在写权锁内重验。原请求摘要和任务号保留在原记录。隔离测试用生产回调安排 30 秒定时消息，冻结后接收并执行下一轮，核对到期且已结清的独立记录没有重新登记。恢复后同一到期记录重新登记，另一笔原领取进度及原文档键完成一次对账。测试进程接管消息处理，生产调度进程及周期配置保持原样。

## 正式放行条件

| 条件             | 所需证据                                                                                                                                                                                                                                                                            |
| ---------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 发布时装配       | [EventHub.Registry](../../../../backend/api/lib/groupher_server/event_hub/registry.ex) 当前在生产拒绝启用作用域。发布配置还须提供可信的索引供应商、账号、环境、索引及写权代次，启动前校验注册表指纹、监听角色、数据库迁移、队列、补扫、作用域以及外部关闭状态。审核与搜索分别核验。 |
| 来源全量覆盖     | 按文章线程、评论、绑定代次与社区范围清点现役及关闭键。以真实选版、修订、删除和权限证据逐键核对增量与重建，记录重复、缺失、越权、漏终局和失败积压。缺证即暂停该范围。                                                                                                                |
| 旧工作与外部请求 | 冻结新增意图前核对部署配置、目标账号与索引。确认原代旧 Outbox、Oban、进度、删除任务及直接写入回执。持久化的未知请求保持阻断。已受理任务通过原任务号只读回查，把凭据写回原代后再继续。                                                                                               |
| 唯一读写         | 确认新版来源已追平，写权成功转入 `owned`。公开路由须从可信请求身份和范围生成授权上下文，接入已经过代次、重建版本和游标验证的文章查询。受控 GraphQL 已提供文章和评论全文、文章摘要和高亮，以及社区及线程筛选。评论摘要、高亮和生产放行继续按各自验收条件执行。                       |
| 回退和性能       | 对同版本、同输入、同适配器及同候选完成 B4 联合对照，保留召回、排序、实时统计、权限及 SQL 证据。至少跨过一次旧周期对账以验证零再生。用真实失败和已领取工作证明停流、保存积压、恢复和追平。                                                                                           |

## 切换顺序与拆除

1. 保留旧查询，先核对线上对象、持久请求和待办。确定源写入暂停窗口和新事实入口，按同一写权锁控制登记与冻结。静态注册范围和数据库写权需共同成立。
2. 阻止旧生产者及周期再生，核对已登记工作的外部结果。排空旧 Article Outbox 的搜索子工作、`CMSOutboxSearch`、`SearchIndex`、Search 下游进度与删除确认。继续处理共享根事件中的缓存、CDN 等其余职责。
3. 对账新来源及索引，接管写权后启用已核准的查询路由。验证旧作业、直接设置、批量投递与迟到确认均被拒绝，复验真实发布、撤回、恢复与删除。暂停期间保存来源及领取记录，恢复只执行原范围并核对当前权威版本。
4. 查询排名、过滤和展示完成无索引指标验收且 B4 通过后，移除旧搜索票数和评论数刷新。涉及 `AsyncStats` 的分支只删除 Search 下游登记，保留 Stats 权威发布、Cache、Preview、Ticket 及其他组的进度和恢复责任。
5. S4.3 再拆旧搜索子工作、定时对账及 Algolia 管理和重建入口前，核对零在途、零再生、旧查询调用者已迁完及回退演练已通过。长期保留仍用于追溯和审计的旧请求证据。收到越权、漏键、迟到写入或持续积压信号，先暂停新写权和目标查询，保全来源、索引版本和原请求凭据。

暂停投影时查询版本和投影写入同时关闭。离线重建需在明确停止来源写入及后台领取、保留受控投影权的窗口执行。恢复查询前核对新重建标识及原游标拒绝。
