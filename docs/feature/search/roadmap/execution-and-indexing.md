# Search 执行与索引

> 状态：planned

[总体设计](search-context.md) · [查询合同](query-contract.md) · [实施清单](../../../migrations/frontdesk-project-search.md)

## 谁执行查询

```text
                         text present AND index: true?
                           /                      \
                         no                       yes
                         |                         |
run     -> CMS.search(query, ctx, pagi)      Search index
suggest -> Accounts.suggest(query, ctx)            |
                                              candidates
                                                   |
                              CMS.search(query, ctx, candidates)
                                                   |
                                     restore order, refill
                                         /           \
                                      run           suggest
                                      page          preview
```

左侧是两个独立例子。没有关键词时，状态、标签和时间等条件直接交领域。有关键词时，仅声明 index: true 的资源由 Search 先查自己的索引。Search 不读业务表，领域不读 Search 表，双方不传 Ecto.Query。Monitor 自行执行日志查询，入口拒绝与实际执行共用一次审计责任，执行前拒绝也要交 Monitor 记录，日志不进入公开建议。

| 资源      | 默认匹配内容             | 负责方                           |
| --------- | ------------------------ | -------------------------------- |
| Article   | title、plain_text        | CMS 按选定版本生成文档           |
| Comment   | plain_text               | CMS 校验父文章和社区绑定         |
| User      | login、nickname          | Accounts 按用途限制发现范围      |
| Community | title、slug              | CMS 查询社区本身                 |
| Log       | Monitor 确认并开放的字段 | Monitor 限定时间窗口和可访问范围 |

## 候选分页

```elixir
def search(_query, _ctx, []), do: {:ok, []}
def search(query, ctx, candidates) when is_list(candidates) do
  visible_hits(query, ctx, candidates)
end
# 分页分支接受 nil、%Pagi.Params.Offset{} 或 %Pagi.Params.Cursor{}，交给领域内的 Helper.ORM.Pagi.run
```

1. 引擎按相关性和稳定键返回有序批次。每项带完整键、命中修订和续取位置。Search 保留原顺序，CMS 批量校验 Gate、绑定、当前版本和业务条件。候选分支不分页，也不把 query.text 再编译为正文匹配。结构化 filter 中显式指定的合法文本谓词仍要执行。实际读取失败返回错误。
2. CMS 只返回有效命中。版本不符、撤权、删除、条件不符均自然排除。只从已确认的当前内容生成摘要与高亮。Search 按原键序恢复顺序。整个读取过程不写索引、不投递任务。
3. run 补取至页长加一或来源耗尽。游标停在最后一个已交付命中处，预读出的下一条留给下页。预算耗尽且无法证明是否有下一页时返回 budget_exceeded。不能根据一批全被过滤就返回空页。
4. suggest 共用同一候选分支。可信用途决定轻量选列和权限，按组补至上限即可，不探测下一页。直接查询用户时 Accounts 先检查可提及范围再限量。按[建议分组](query-contract.md#建议分组)区分成功空组、超时和预算耗尽。

S1 候选策略见[批取对照](../../../migrations/frontdesk-project-search.md#s1--本地引擎与增强实验依赖-s05)。首批按交付和预读需要取，未补足时增至 64、128，受剩余候选预算约束。已达到 64 条的首批直接增至 128。每批先确认资格再按原序截取，超出交付和预读的命中留给下次重新确认。建议达到限量立即停止。

## 索引字段依赖

S0 按资源、字段和生产入口登记下表，逐项绑定变更测试。字段有多种用途时取所有依赖的并集。首期使用领域声明和合同测试，不增加字段 DSL。

| 变化                             | 召回、过滤或排名                       | 资格与展示                | 同步动作                                |
| -------------------------------- | -------------------------------------- | ------------------------- | --------------------------------------- |
| 标题、正文、正式 Doc 版本        | 全文相关性                             | CMS 选取公开内容          | 更新对应文档，草稿不推进公开修订        |
| 评论创建、编辑、删除             | 评论独立召回                           | 父文及绑定限制            | 更新评论键，父文章评论数另判            |
| 标签、状态、时间、作者、slug     | 逐字段确认是否进入索引过滤、排序或正文 | 纯展示可回读              | 仅索引依赖改变时更新受影响键            |
| 点赞、评论、回复数量             | 现有配置参与排名，目标只作领域过滤     | 当前公开 Stats 批量回读   | B4 和联合切换前保留旧刷新及统计发布保护 |
| 私人收藏、本人点赞、单个读者失权 | 领域条件                               | 当前 Fact 和 Gate         | 不以私人状态改共享文档                  |
| 删除、审核、发布、解绑           | 影响可检索资格                         | 当前 Lifecycle 和 Binding | 按键或范围撤回，重新纳入需更高修订      |

[现有 Algolia 设置](../../../../backend/api/lib/groupher_server/cms/search_artiments/algolia.ex)包含互动指标，切换前核实实际平台配置。S2 合并版的 [Interaction 下游登记](https://github.com/groupher/groupher/blob/e8d375fb0/backend/api/lib/groupher_server/cms/interactions/projection/async_stats.ex#L515-L539)仅对 article/upvote 追加 Search Progress。收藏、表情和评论点赞不能计入取消该路径的收益。独立核对评论工作流的父文章指标与文章完整投影。

## 文档与变更

```text
CMS write + EventHub.emit (one transaction)
             |
        Search Listener / key or scope + revision
             |
       CMS.documents -> FrontDesk.project -> Search PostgreSQL
                                               |
                                    atomic revision check
```

稳定键为 `{type, thread, resource_ref, scope_ref}`。文章使用规范小写 UUID，评论使用正 bigint 的规范十进制表示，分别按字节和数值排序。scope_ref 指向逻辑绑定实例，双绑定各有一键。迁出终止旧实例，迁回分配新实例。slug、物理绑定行、定位路径、展示名和当前票数均不参与键生成。Search 保存社区引用与父文 UUID，拒绝同键更换原身份。

独立存储由 [迁移](../../../../backend/api/priv/repo/migrations/20261226010700_create_search_documents.exs)建立。search.documents 只保存规范标题、纯文本与版本凭据，空正文有效。文章使用 snapshot_id，评论使用 body_version 和 body_hash。search.index_state 管理 artiments 的重建状态和 rebuild_id。普通读写在事务内共享锁定状态行，重建期间拒绝请求。撤回和终局均清空内容，查询仅取 active 行。

| 变化                             | 写入规则                                                                                                                                                                                                        |
| -------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 正文或标题更新                   | 同事务推进受影响键修订并登记 EventHub 事件，按当前内容批量生成                                                                                                                                                  |
| 文章取消发布、重新发布           | 撤回不再可检索的绑定，重新发布时按当前有效版本重新生成                                                                                                                                                          |
| 评论删除、销毁                   | 按 [Comments.Lifecycle](../../../../backend/api/lib/groupher_server/cms/comments/lifecycle.ex) 分别覆盖 :visible 到 :deleted、:visible 或 :deleted 到 :destroy。撤回受影响文档，不允许删除或销毁后转回 :visible |
| 平台或社区审核限制生效、解除     | 由 CMS 判定实际影响的全部绑定，撤回失去资格的文档。解除后只恢复仍符合条件的文档                                                                                                                                 |
| 父文章删除、解绑或可检索状态改变 | 同时重算对应绑定下的评论。父文章重新发布时，已删除、已销毁或仍受 ReviewBlock 限制的评论不得重现                                                                                                                 |
| 解除绑定或删除                   | 只对受影响键清除正文，保留修订及删除标记。领域允许重新纳入时使用更高修订                                                                                                                                        |
| slug、作者显示名改变             | 仅展示时回读最新值。如果加入检索字段，必须同步推进全部受影响键                                                                                                                                                  |
| 模块关闭或读者撤权               | 立即按当前能力和领域权限拒绝，不依据某个读者的结果修改文档                                                                                                                                                      |

CMS 对增量变更和全量枚举使用相同的可检索规则。单键变更推进文档修订，批量资格变化推进范围修订，均在业务事务登记 EventHub 意图，撤回时移除检索内容并保留删除修订。单个读者的可见性不决定文档存废。按[评论审核测试](../../../../backend/api/test/groupher_server/cms/comments/review_blocks_test.exs)区分待审核与实际限制。ReviewBlock 独立于 Lifecycle，解除限制时重新检查父文章、绑定和评论状态，普通评论不能虚构社区级 ReviewBlock。共享评论需检查所有受影响绑定。

父文章撤回、重新发布或解绑时，前台仅更新权威状态、推进相应 Article / Binding 范围修订并登记可靠意图。禁止在前台逐评论登记，单条 SQL 改写全部评论同样不合格。后台通过 EventHub 有界领取，按稳定键合并权威资源与已登记历史键，覆盖物理删除后仅存于索引的目标。持久化扫描边界、范围修订、游标和独立子项，续页位置与本页交接同事务。并发新增、编辑、删除通过同事务增量追赶。对账边界内所有键及后续变化的交接和确认，区分扫描结束与实际同步完成。注入中途退出、重领和并发解绑，验证无漏键、无越界确认。

S2.1 按 article_revision、binding_revision、resource_revision 逐维比较，文章的资源修订等于文章修订。相同修订和内容幂等，同版本不同内容报冲突。新值各维均不小于旧值且至少一维推进才可替换。各维均不大于旧值时拒旧，交叉变化重新取证。withdrawn 可在更高修订恢复，deleted 永久终止。范围 7 发布、评论 11 删除、范围 8 撤回、9 重发后迟到的评论 10 不能复活。重建与重放保留删除下界，rebuild_id 仅控制游标。

[独立存储测试](../../../../backend/api/test/groupher_server/search/documents_test.exs)使用夹具修订。Search.persist_documents 每批 1～100 项，先拒绝批内重复键，再按完整键顺序插入缺项、锁定全部目标、比较并批量更新。任一冲突整批回滚。真实权威来源及事务重验由 S2.3 接入。

[CMS 批量来源](../../../../backend/api/lib/groupher_server/cms/search_artiments/documents.ex)限定内部索引上下文，actor 为 nil，purpose 为 index。可信 index_scopes 按逻辑实例提供父文、thread、社区引用及物理绑定 ID。CMS 核对绑定和社区，按单实例先枚举文章、再按评论 ID 升序扫描。scan_keys/2 接收 scope_ref、limit 和 after，空页为末尾。documents/2 按输入顺序返回内容及状态，每批 1～100 键。错绑、重复、缺失来源或选版失败拒绝整批。公开选版和评论所需字段分别用 FrontDesk.project/2 投影。评论只读取 version、body_hash、plain_text，明确标记选列。文章进入回收站仍可恢复，按 withdrawn 处理。文章 destroy 和评论删除、销毁按 deleted 处理。

Doc 的 Gate 读取同时依赖公开树与正文。CMS 批量核对已发布 Doc 的公开头、正文与快照归属，缺失或错版使整批失败，避免误撤回文章和同范围评论。只在校验通过且 Gate 真实拒绝时撤回。

S2.3 隔离验证新增 [CMS 修订存储](../../../../backend/api/priv/repo/migrations/20261226011300_create_search_revisions.exs)。文章、绑定实例、评论各自持有修订头和不可变步骤。创建与发布必须核对原操作的 ArticleEvent 和最终选版。命令持有来源锁后，在最终状态调用 [Revisions.record_in_transaction/2](../../../../backend/api/lib/groupher_server/cms/search_artiments/revisions.ex)，每个目标只推进一次。相同操作及证据可重放，冲突由外层事务整体回滚。文章和范围开闭独占父头，纯评论共享父头，随后按目标类型和规范文本键锁子项。

回收恢复按 Article 的最终生命周期登记修订。恢复到 `draft`（包括曾发布的 Doc）推进无公开快照的 `withdrawn` 修订；恢复到 `published` 或 `archived` 且存在当前公开快照时登记 `live`。仍处于 `deleted` 的 Article 拒绝登记 `restore`。

评论从 `deleted` 进入 `destroy` 时，仅在当前修订为删除步骤的前提下推进一次 `deleted` 墓碑。同一操作可重放；销毁后不能用新操作重复推进或恢复可见。

每次绑定开闭推进父文 scope_epoch。关闭时固化原父修订及关闭边界。[RevisionHistory](../../../../backend/api/lib/groupher_server/cms/search_artiments/revision_history.ex) 以原实例及关闭步骤校验终局，批量读取关闭前的评论修订。历史枚举要求内部索引用途及原实例授权，从原文章键续到关闭前的评论 ID，且不依赖现存的物理绑定。迁回分配新实例，晚到评论不能进入旧范围。无键、缺证、错绑、跨父和重复键整批拒绝。历史身份不授权当前读取。

[RevisionProjection](../../../../backend/api/lib/groupher_server/cms/search_artiments/revision_projection.ex) 仅供已准入来源事务使用。先锁定当前绑定及请求范围涉及的社区生命周期，再按文章 ID、社区 ID 顺序锁定批次中的实际绑定配对，最后锁定父文章并重验绑定集与活动实例。调用 CMS.documents 后对照修订步骤及选版。确认时重取整批，旧内容或旧版本拒绝写入。已关闭范围只按历史凭据写终局。[隔离用例](../../../../backend/api/test/groupher_server/cms/search_artiments/revisions_test.exs)显式组合来源接口，验证重建拒写、原事务回滚及旧实例保护。现役刷新保留，正式接线、规则域和社区模块变化、领取重验及后台批次仍待 E5、E6 联验。

单键增量任务携带键与修订，按权威来源生成当前内容或明确删除。失败不能推断为删除。写入原子比较修订，重复幂等，旧写不得覆盖新内容或复活删除项。只重试未确认项。

S2.3 用同一父文章分别挂 1、100 和 10,000 条评论，执行取消发布、解绑和审核限制。固定绑定数，分别记录写事务 SQL 数与耗时、写入行数、锁等待、WAL、事件数、实际影响键数和后台批次。核对无逐评论查库，分开报告用户操作耗时（请求开始至响应，单列事务耗时）和后台同步耗时（事务提交至全部受影响键更新完成，含排队）。

另用 10,000 条评论夹具验证乱序。取消发布后，让旧 Worker 在生成一批撤回操作后、写入索引前暂停。重新发布并等较高修订的同步完成，再放行旧批次。检查该批次覆盖的有效键确实与新写入重叠，逐键核对最终修订与检索内容。仍受限制或已删除的评论不得恢复。

```text
request -> commit T1 -> response
               |
               +-> EventHub -> last affected key updated T2
```

S4.1 暂停消费，在 T1 后、T2 前以已失去访问权的读者执行 run 和 suggest。即使索引仍命中，领域确认也必须排除旧内容。优先集合更新或有界批处理，依据实测决定是否需要进一步拆分。

另测仅撤销读者 A 的单条访问权，保持资源可用且读者 B 仍有权访问。撤权提交后记录共享索引和队列基线。A、B 依次用相同条件执行 run 和 suggest，A 看不到目标，B 仍命中同一键。两次读取之间不消费任务，读取后索引和队列均与基线一致。

## 停机重建

[停机命令](../README.md#postgresql-索引停机重建)为 `mix search.rebuild --offline`。应用和后台写入停止，来源固定。重建独占 `search.index_state` 中的 Artiments 状态，普通索引访问和重建互斥；锁冲突返回 `index_unavailable`，避免持有 CMS 来源锁等待索引锁。一个事务内只清除活动文档，保留撤回、终局和 CMS 权威修订。按逻辑实例 ID 续取范围；活动实例经 `CMS.scan_keys` 和 `CMS.documents` 的实现枚举和重取公开选版，关闭实例按原实例的关闭 epoch 枚举历史键。每批回读核对键、绑定、版本及内容，最后核对活动总数。失败回滚全部文档改动，修正后从头执行。旧任务重新读取权威状态。只有核验成功才更新持久化的 `rebuild_id`，该值为[索引游标校验](query-contract.md#分页与排序)准备。

```text
publish -> edit -> unbind -> block -> unpublish -> republish -> unblock
                         |
             expected keys and fields (fixture)
                 /                        \
        incremental snapshot  <---->  clean rebuild
```

夹具独立声明每一步预期，禁止调用生产可检索判断、scan_keys 或 documents 生成期望值。例如 A、B 双绑定文章和可共享评论初始各有两个键，解绑 B 后只剩 A 的两个键。平台 ReviewBlock 生效后仅剩 Article@A，父文章取消发布后为空，重新发布后仍只有 Article@A，解除评论限制后才恢复 Comment@A。

测试在各关键状态分别固定来源，等待增量处理完成并保存有效文档快照，再从相同业务状态重建。增量和重建分别与夹具预期核对，再相互逐键比较集合、绑定、来源修订和实际可搜索字段，不能只比较总数。删除标记和 rebuild_id 不参与有效文档比较。

再复用 S1 固定语料，在增量同步完成后和重建成功后分别执行真实索引查询，按完整键断言命中。唯一包含 Docker 的标题由“Docker 安装教程”改成“Kubernetes 安装教程”后，旧词不得再命中该键，新词与“安装教程”应命中。取消发布时三词均不命中，重新发布仅命中当前版本的词。另用独立删除夹具验证删除后所有词均不命中。直接调用 S1 检索实现，避免领域回读掩盖过期索引，也不依赖 S4.1。

## 性能对照

主路径使用纯 PostgreSQL，不要求安装扩展。引擎语法、评分和存储细节留在实现内部。可选增强仅在允许数据出域时接收对应正文、搜索词或向量。禁止出域时使用等价本地能力或明确拒绝。

S1 可在隔离夹具中对照候选批取和 PG 内部 JOIN。保证授权、版本、排序和数据分布一致，先对照结果键，再记录 EXPLAIN (ANALYZE, BUFFERS)、SQL 往返、传输行数和耗时。实验不引入生产接口，也不阻塞 S2。S4 在真实领域查询上复测主路径。
