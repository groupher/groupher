# Ticket V2：Article 基础能力与 Ticket 领域扩展

> **2026-11-14 Docs 目标更新：**本文关于 DocLifecycle、Doc branch 和 Doc 单篇状态的说明记录 Ticket V2 编写时的 Docs 合同，已由 [Docs 发布队列合同](../../migrations/docs-publish-queue-refactor.md) supersede。Doc 现在与普通 Article 共用 ArticleLifecycle / ArticlePublic；Ticket 自身的 Lifecycle 和单 Community 语义不受此决定影响。

> 状态：V2 已实现，完整本地验收仍未全部通过（2026-11-02）。R11 Activity 补齐与迁移拒绝路径已过 54 项定向回归；最近一次默认后端全量复验为 2,454/2,455 passed、1 excluded，既有 Assets/Press 批量用例超时，补充迁移测试后未重跑全量。此前 2,449 项全通过及前端 296 files/1,245 tests 是上轮证据，不能替代本轮门禁。新 migration 已在 `groupher_server_test` 完成空库重建验证；生产/共享环境和真实 CDN/URL smoke 未执行，见 R01/R12 与最新 R11 记录。
>
> 本文在冲突处取代 [T0 出口合同](roadmap/t0-contract.md)与[首轮实施记录](roadmap/implementation.md)的 `held`、`TicketState.public_visibility`、`TicketEvent`、`TicketPost`、关联 Post 全部公开、Ticket 不接入 Article Lifecycle 等约定。来源关系完整替换为 **TicketSource / cms.ticket_sources**，来源分类字段统一使用 **type**，首批仅支持 Post。未列出的 T0 能力（User/Worker/Case、看板、编号、搜索、统计、通知受众等）继续作为功能范围。**V2 直接替换旧实现；用户已确认全部旧 Ticket/Article 及评论、互动等关联数据可清空重建。**具体销毁范围与步骤见第 7.2 节，不做旧业务数据回填、兼容读取或双写。本文件描述当前代码合同；[V2 实施追踪](roadmap/inventory.md#v2-实施追踪)记录本地代码和测试库演练证据，并明确部署环境切换不在本轮范围。

## 1. 必须保持的边界

| 能力                        | 唯一事实源与职责                                                        | Ticket 的使用方式                                                                                                                                                                 |
| --------------------------- | ----------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 稳定身份、Community binding | Article / ArticleBinding                                                | `thread=:ticket`，沿用稳定 ID；Ticket 不进入普通 Post feed 或通用互动自动生成面。                                                                                                 |
| 草稿、内容版本、公开投影    | Article Draft、Revision、ArticlePublic                                  | Ticket 的内容命令通过共享边界保存草稿、选择公开 revision；标题、摘要、正文不在 Ticket State 另存一份。                                                                            |
| 发布生命周期                | ArticleLifecycle                                                        | `:draft` / `:published` 等基础状态与转换只在此处保存；新模型只使用 `:draft`，不保留 `:draft_only` 别名。                                                                          |
| Ticket 工作生命周期         | `CMS.Tickets.Lifecycle`                                                 | User/Worker 的 TODO/WIP/DONE、Case 的 OPEN/RESOLVED，含转换规则、版本和状态阻断。它是 Ticket 领域 Lifecycle，不替代 Article 发布 Lifecycle。                                      |
| Ticket 业务事实             | `CMS.Model.TicketState`                                                 | type、工作状态、优先级、排期、排序等；负责人等业务关系由 Ticket 专属关系模型管理。不保存第二份公开状态或 `current_revision_id` 内容指针。数据库表可以继续叫 `cms.ticket_states`。 |
| 读取与操作准入              | `CMS.Gate`、Article Gate、Ticket Gate                                   | Gate 管 actor、action 和可组合读取 scope；Lifecycle 管状态与合法转换。Ticket Gate 依赖 Article Gate，Article Gate 不引用 Ticket。                                                 |
| 来源关系与公开引用          | TicketSource，首批 `type=:post`；组合 Article Gate 的 Post public scope | 完整替换 TicketPost；关系记录不因审核隐藏而删除，公开投影只返回当下可见 Post。                                                                                                    |
| 历史与异步效果              | `Activity.Ticket`、CMS Domain Outbox、Receipt                           | TicketLog 记录状态前后值和来源；Outbox 承载缓存/通知意图；Receipt 处理需重试的命令。目标模型没有 `TicketEvent`；TicketUpdate 保存进展内容。                                       |

依赖方向固定为 `Ticket Commands / Query / Gate -> Article 基础设施及 Article Gate`。Article 的 Lifecycle、Draft、Revision、Public、Gate 不包含 Ticket 工作状态字段或 Ticket 专属关系逻辑。Ticket 的 `State` 只是领域扩展；不得把 `public_visibility` 换名后继续作为并行发布事实。现有 `TicketState.current_revision_id` 也须由共享 Draft / ArticlePublic 取代，不留另一份“当前内容”权威。

GraphQL、CLI、API、Agent、Bot 等入口的协议适配由[统一接入层](../../architecture/cms-multi-entry-boundary.md)处理，不新增 Ticket 专用 transport 或接入框架。Ticket 只提供自身业务查询和命令；来源关联与提交后的异步联动属于 Ticket 领域合同。

## 2. Gate 与两个 Lifecycle 如何协作

```text
公开 Ticket 列表/详情
  -> CMS.Gate.scope(query, actor, :read, %Scope.Ticket{...})
  -> Ticket Scope 先组合 Article Gate 的基础公开条件
  -> 再附加 Ticket type、Community、关系等专属条件
  -> 返回一条可组合的 Ecto.Query，由 Reader 执行

Ticket 写命令
  -> 加载并锁住规范资源
  -> CMS.Gate.with_check(actor, action, resource, callback)
  -> ArticleLifecycle 或 Tickets.Lifecycle 校验并执行目标转换
  -> Persist 写入 + Activity + Outbox（同一事务）
  -> Receipt 确认 / 提交后效果投递
```

“先 Article Gate，再 Ticket Gate”是 **查询组合顺序**；调用方只调用 Ticket Gate。代码依赖箭头为 `Ticket Gate -> Article Gate`，通常生成一条 SQL，而不是执行两次数据库读取。通用 Gate 只根据 Ticket 的强类型 Context 分发；它不认识 TODO、WIP 等字段。Ticket Gate 消费 Ticket State / Lifecycle 提供的事实。Post 引用过滤也复用 Article Gate 的 Post public scope，不在 `Tickets.PublicPosts` 等辅助模块复制 moderation、trash、ReviewBlock 条件。Article Gate 本身仍负责 Ticket 的基础公开资格（ArticleLifecycle、审核限制等）；Ticket Gate 追加业务条件。

写路径按 [CMS Command、Gate、Lifecycle 与 Persist 边界](../../migrations/cms-command-gate-lifecycle-persist-boundary.md)执行：Resolver 只做协议转换；`CMS.Tickets` facade 委托 `Commands.<Action>.execute`；Command 在一个事务内完成锁、Gate、Lifecycle、Persist、Activity 和 Outbox；Persist 不另开事务。需要 ambiguous-commit 恢复的创建、发布、转 Draft 等命令接 `CMS.Command` Receipt。

## 3. Draft 与发布

这里有两个不同概念：**Lifecycle `:draft`** 表示“当前不公开”；**内容 Draft 工作区**保存尚未发布的编辑内容。已发布 Article 可以有内容 Draft，Lifecycle 仍是 `:published`。新模型在 ArticleLifecycle 设置只写一次的 `first_published_at`（Ecto `:utc_datetime`、数据库 `:timestamptz`）：`draft + nil` 表示从未发布，`draft + 非 nil` 表示发布后撤回；Doc 分支在自己的 DocLifecycle 保存同名首次发布时间，不借 Article 全局状态判断 branch。`ArticlePublic.published_at` 表示最近一次发布，不承担首次发布时间。Post/Blog/Changelog/Ticket 首次发布都写 `published` Activity；`first_published_at` 是状态判断权威，不依赖 Activity 是否可查询。

首次时间由数据库拥有：为 ArticleLifecycle、DocLifecycle 分别建立 `article_lifecycle_first_publication_guard`、`doc_lifecycle_first_publication_guard`。新生命周期默认为 null；首次进入 published 时，BEFORE trigger 在字段仍为 null 的条件下写 `date_trunc('second', transaction_timestamp())`，普通 SQL/应用不得自行传入非 null 的首次时间。另设同表 check：`state = 'published'` 时 first_published_at 必须非 null。已有非 null 值后，任何 UPDATE 将其清空或改为不同时间都拒绝，撤回/重发/Trash Restore 和 Doc 分支转换保留原值；相同值更新合法。Draft 状态不得单独补写该字段。Persist 通过 RETURNING/`read_after_writes` 读取实际 UTC 值，再构造 Activity/Confirmation；应用层 guard 不替代数据库约束。

两个 guard 不提供运行时 SQL 维护旁路，`cms_ticket_write` 也不能改写首次时间。全量内容重建删除旧生命周期后，新内容身份从 null 开始；完整环境快照恢复按第 7.2 节执行。若以后需要修正错误的首次时间，应制定独立数据修复方案，不能把日常 UPDATE 或关闭 trigger 作为产品入口。R01/R08 的证据须包含普通角色及受控写入角色的直接 SQL 正负向用例。

1. 直接用 `:draft` 取代旧 `:draft_only`；ArticleLifecycle 增加 `:published -> :draft`，`draft -> published`、`deleted -> draft` 等合法转换。`TrashedArticle.restore_state` 同步改名；DocLifecycle 的 branch 状态也改名，但 Doc 的发布/撤回能力仍由 Doc branch/release 合同单独控制。所有数据库 check、Ecto enum、GraphQL enum 与调用方只接受新值，不加旧值别名。
2. Ticket 新建先有 Draft。预览确认后发布：保存当前 Draft，创建/选择不可变 Revision，更新 ArticlePublic，执行 ArticleLifecycle 转换；全部在同一事务。MoveToDraft 若尚无内容 Draft，须从当前公开 Revision 建立工作区；再次发布必须使用当前 Draft，不能意外重用撤回前的旧公开内容。
3. 已发布 Ticket 首次编辑经第 3.4 节 EnsureDraft 建立共享 Draft 工作区；未发布修改不影响 ArticlePublic。明确发布后才替换公开 revision。只变更优先级、排期或工作状态不创建内容 Revision；只有规范化内容实际改变才创建 Revision，`content_hash` 按共享规则重新计算。Worker/Case 也使用 Draft 保存内部内容，不通过 Ticket State 指向私有 Revision。
4. 已发布 Ticket 转 Draft 后，Article ID、binding、Revision、ArticlePublic 指针与已有互动事实保留；公开读取和写入由 Gate 拦截。再次发布从当前内容 Draft 选择 Revision，并原子更新 ArticlePublic 与 Lifecycle。
5. Ticket 工作状态与发布状态互不代替：TODO/WIP/DONE 都可处于 Draft 或 Published。只有 Published User Ticket 且自身无任何 active ReviewBlock 时，才允许新建 PUBLIC TicketUpdate 或公开通知；`ai_review_hold` 也阻止这两项能力。已有 PUBLIC Update 在 Draft 或 active ReviewBlock 期间隐藏；再次发布时预览**全部将恢复展示的公开 Update**，管理员确认后一起恢复。含违规内容的 Update 须先按 supersede 规则修正；Ticket 自身有任何 active ReviewBlock 时拒绝 Publish。

普通 Article 撤回后，已有 upvote/comment 的数据继续绑定稳定 Article ID，不删除。技术合同默认 Draft 期间阻止公开读取和新互动，重新发布后原互动恢复可见；是否向作者提供撤回按钮、旧评论是否重新露出，是各 Article 产品入口的后续决定，不阻塞底层转换能力。上线前各入口须明确 Gate 和 UI 策略。

### 3.1 Ticket 内容读模型与搜索

公开 Ticket 只读 `ArticlePublic -> ArticleRevision/ArticleBodySnapshot`；内部 Ticket 优先读 `ArticleDraft -> ArticleBodyDraft` 作为当前工作内容，若没有 Draft 则读 ArticlePublic。内部详情同时单独返回已发布内容及 `hasUnpublishedChanges`，避免把工作标题误认为公开标题。Worker/Case 的内部内容始终走 Draft。`TicketState.current_revision_id` 从模型、查询和数据库约束中删除；内容版本由 ArticleDraft/ArticlePublic 唯一决定。

内部搜索以**当前工作标题**为准：有 Draft 搜 `ArticleDraft.title`，无 Draft 搜 `ArticlePublic.title`；两个索引各自支持规范化前缀，不使用跨表 `COALESCE` 表达式索引。结果按 `(规范化工作标题, article_id)` 稳定排序并分页。公开列表与详情始终搜/排公开内容。原 Revision 标题索引不再是内部搜索的权威；Ticket Query、Worker/Case 子项、GraphQL `title/digest/body` 都遵守同一选择规则。

### 3.2 并发版本与编号

| Command                                  | 必须提交的版本                                                                                   | 事务内再校验                                                                                                             |
| ---------------------------------------- | ------------------------------------------------------------------------------------------------ | ------------------------------------------------------------------------------------------------------------------------ |
| EnsureDraft                              | `expectedLifecycleVersion`                                                                       | 锁内检查当前公开 revision；没有工作区则复制，有工作区则返回现有 Draft，绝不覆盖。                                        |
| SaveDraft                                | `expectedDraftVersion`、`expectedLifecycleVersion`                                               | 同时匹配工作区和发布生命周期；防止 Publish 后重新建 Draft 时版本号复用，旧 autosave 写入新工作区。不改变工作状态或关联。 |
| Publish                                  | `expectedDraftVersion`、`expectedLifecycleVersion`、`expectedWorkflowVersion`、`expectedPreview` | 内容、公开状态、关联集合与可见 Post；三个版本和预览锚点都与已审核快照一致。                                              |
| MoveToDraft                              | `expectedLifecycleVersion`                                                                       | 当前仍为 Published；状态转换与效果原子执行。                                                                             |
| 工作状态/优先级/排期/负责人、link/unlink | `expectedWorkflowVersion`                                                                        | Ticket State 及关联关系；关系变化递增 workflow 版本。                                                                    |
| PUBLIC Update                            | `expectedLifecycleVersion`、`expectedWorkflowVersion`                                            | Ticket 仍为 Published User Ticket，且自身没有任何 active ReviewBlock；INTERNAL Update 只需 workflow 版本。               |

GraphQL 按第 3.5 节返回三个版本、发布状态与内容。移除含混的单个 `version`、`visibility`、`events` 字段，不保留别名。Ticket 自身 ReviewBlock apply/end 即使不改变发布状态，也递增 `lifecycleVersion`；关系和来源可见性变化递增受影响 Ticket 的 `workflowVersion`，自动降级同时递增 `lifecycleVersion`。PUBLIC/INTERNAL Update 的追加或 supersede 递增 workflow 版本，旧预览必须重新读取。Publish 预览同时携带三个版本、可见来源的 Post ID/公开 revision ID 和将展示的 PUBLIC Update ID；事务内逐项重查，变化则拒绝旧预览，不新增第四个持久化版本。内部查询返回 `publicationPreview`，由按 ID 排序的可见来源关系 ID / Post ID / 当前公开 revision ID 与有效 PUBLIC Update ID 计算 SHA-256；它是临时比对锚点，不是数据库字段。Publish 必须提交该值为 `expectedPreview: String!`，在来源 Post 与 Ticket 锁内重新计算比对。

新建 Draft User Ticket 只有稳定 UUID 和唯一 Community binding，**不占 `inner_id`**、没有公开 URL。首次发布才通过共享编号 primitive 分配社区编号；转回 Draft 后保留编号，公开直访 404，再发布复用原编号。Worker/Case 不获得公开编号。`ticket_state_article_guard` 对 User 创建即需编号的旧约束必须替换。

### 3.3 共享 Publish 的使用边界

Ticket Publish 通过第 3.6 节 `Tickets.Content` 适配层复用从 Draft/Revision 提取的基础内容 primitive、ArticlePublic.select、ArticleLifecycle 和编号 primitive；由 Ticket Command 编排 Gate、来源校验、Ticket Activity、审核、Outbox 与通知。**不得直接调用现有 Draft.Store 的整条创建/保存/恢复流程，或普通 Article Publish.Target/Effects.Publish 的整条流程**；前者会进入 typed extension/tag 分支，后者还会产生 ArticleStats、PostState/标签、普通文章计数、搜索/feed 或管理员新文章通知。普通 Article 的 `published -> draft` 也须在 Command 事务及效果层同步撤下搜索/feed、修正社区/作者计数、purge 公开缓存、写 Activity；重发仅恢复一次，不重复计数。Article ID、评论与互动事实保留，但 Draft 期间 Gate 阻止公开读写。

### 3.4 Published Ticket 首次编辑

`CMS.Tickets.Commands.EnsureDraft.execute` 是内部编辑入口，由 Workbench 在进入编辑时调用；接 Gate、Command Receipt 和 `expectedLifecycleVersion`。它遵守第 4 节先取得 Community admission，再在同一事务锁定 Ticket Article/Lifecycle 并检查 Draft：存在则返回其真实版本及内容；不存在且为 Published User Ticket 时，通过 `Tickets.Content` 从锁内读取的 ArticlePublic Revision 复制工作区。该能力提取自 `Draft.Store.ensure_from_public` 的基础 body/refs/head 逻辑，不能直接调用其现有 typed extension/tag 路径。初始 `draftVersion=1`，不改变 ArticlePublic、publicationState 或 workflowVersion，不创建 Revision，也不发送公开通知。primitive 必须加入调用方事务，不另开提交边界。

Create 总是建立版本 1 的 Draft；Draft User 和 Worker/Case 缺少工作区是完整性错误，不能从公开内容回退。MoveToDraft（含系统自动降级）缺少工作区时也使用同一创建 primitive。Publish 最终为 Published 时删除已消费的 Draft 工作区；若同事务审核使最终状态为 Draft 则保留工作区。删除后首次编辑再次 EnsureDraft。每次 Publish（包括 Published→Published 的内容重发）及 MoveToDraft 都递增 lifecycleVersion；SaveDraft 校验该版本，避免旧工作区 version=1 与重建后的 version=1 相撞。其他删除/重建 Draft 的新增入口也须遵守此 guard。两次并发 EnsureDraft 在相同 Article 锁和唯一约束下返回同一个工作区；相同生命周期版本但已有 Draft 时不覆盖内容。EnsureDraft 的 Receipt 确认首次结果；再次打开编辑器须重新读取内部详情，不能以旧 Receipt 的版本覆盖后续 autosave。

SaveDraft 不接受 `null`、0 或虚构的 Draft 版本，也不隐式创建工作区。无 Draft 返回明确的 `draft_not_found`，客户端重新读取并 EnsureDraft；Draft 或 Lifecycle 版本冲突均要求重新读取，不静默覆盖。EnsureDraft 与 Publish/MoveToDraft 并发时，Lifecycle 版本和 Article 锁保证复制的公开 revision 与提交时状态一致。

### 3.5 GraphQL enum、权限与 nullability

Ticket 专用 `TicketPublicationState` 只有 `DRAFT | PUBLISHED`，映射 ArticleLifecycle 的同名状态；不保留 `HELD/INTERNAL`。User 可为两者；Worker/Case 的 ArticleLifecycle 始终为 `DRAFT`，Gate 与数据库均拒绝其 Publish。普通 Article 的 archived/deleted/destroy 不经 Ticket 产品命令暴露。公开查询只返回通过 Ticket Gate 的 Published User Ticket；不满足时详情为 null/404、列表排除整行，不能以空字段对象泄露 Draft。

以下是 Ticket GraphQL 对象的字段声明；nullable 字段在内部读取仍有表中保证。公开查询固定返回私有字段 null，不因 viewer 恰有管理员身份而自动切成内部结果；调用内部 query 必须通过 `ticket.read_internal`。`TicketContent` 沿用共享内容表示，`title/digest/body` 均非 null（空摘要/正文使用现有规范化空值），对象是否存在由下表决定。

| 字段及 GraphQL 类型                             | public User | internal User                                                                 | internal Worker/Case               |
| ----------------------------------------------- | ----------- | ----------------------------------------------------------------------------- | ---------------------------------- |
| `publicationState: TicketPublicationState!`     | `PUBLISHED` | `DRAFT` 或 `PUBLISHED`                                                        | `DRAFT`                            |
| `lifecycleVersion: Int`、`workflowVersion: Int` | null        | 非 null、正整数                                                               | 非 null、正整数                    |
| `draftVersion: Int`                             | null        | 有 ArticleDraft 时非 null，否则 null                                          | 非 null                            |
| `publicationPreview: String`                    | null        | 非 null 的 64 位十六进制预览锚点                                              | 非 null，但不开放 Publish          |
| `draftContent: TicketContent`                   | null        | 有 ArticleDraft 时返回；否则 null，不把 Public 伪装成 Draft                   | 非 null                            |
| `publishedContent: TicketContent`               | 非 null     | 有 ArticlePublic 则返回，包括撤回后保留的上次发布内容；从未发布为 null        | null                               |
| `hasUnpublishedChanges: Boolean`                | null        | 非 null；无 Draft 为 false，无 Public 为 true，其余比较规范化内容 fingerprint | null（内部内容不提供对外发布差异） |
| `innerId: ID`                                   | 非 null     | 从未发布为 null，曾发布后保留                                                 | null                               |
| `activity: TicketActivityConnection`            | null        | 经内部 Gate 的分页结果，空结果为 `entries=[]`                                 | 同 internal User                   |

`title/digest/body` 的公开值取 publishedContent，内部值取 draftContent，否则取 publishedContent；内部 User 两者都缺失是完整性错误。GraphQL SDL、resolver、生成类型、Workbench 初始化和 public query 字段拒绝/置空用例一起验收。版本 1 的新 Draft 存在不必然意味着内容已改变；内部 User 的 `hasUnpublishedChanges` 必须比较内容，不能只判断 Draft 行有无。Worker/Case 的 autosave 提示依据本地未保存输入和 Draft 版本，不显示对外发布差异徽章。

### 3.6 Ticket 的共享内容、标签与资产适配

目标选择固定为：**User/Worker/Case 都使用不带 typed extension 的通用 ArticleDraft/ArticleRevision；不新增 TicketDraft/TicketRevision。**正文仍归 ArticleBodyDraft/ArticleBodySnapshot；Ticket State 只保存业务事实。现有 Draft.Store、Revision.Persist 的 typed model 映射仅适用于普通 Article/Doc，直接传 `:ticket` 会进入 Map.fetch!/标签/typed 写入路径；“复用”要求先提取基础 primitive，不能把 Ticket 塞入任意普通 thread 分支。

`CMS.Tickets.Content` 是 Ticket Command 调用的事务内内容适配层，接收已授权并锁定的 Article、规范 Community 和版本，不另开事务、不取代 facade/Gate。它组合共享的 Draft body/head、规范化 fingerprint、Revision snapshot/head、ArticlePublic 和 `Assets.Refs` primitive。共享基础模块不引用 TicketState/TicketTag/TicketAssetRef；普通 Article/Doc 的 typed orchestration 留在原 owner，未知 thread/能力组合继续拒绝。具体共享函数签名在 V2-0 盘点并冻结；V2-1/2 必须用真正的 `thread=:ticket` 跑通 Create/Save/Ensure/Publish/删除工作区，不能只证明普通 Post primitive 可运行。

| 面                           | Ticket 的持久化与命令责任                                                                                                                | 与共享内容的协作边界                                                                                                                                                             |
| ---------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Draft/Revision               | 共享 ArticleDraft、ArticleRevision 与 body 表；没有 Ticket typed 扩展行                                                                  | 提取基础 create/update/copy/freeze/delete-workspace；跳过 typed create/get/update/delete、typed fingerprint 与 ordinary cover 分支；普通 Article/Doc 回归保持原有 typed 语义     |
| 标题/摘要/正文 fingerprint   | 共享规范化算法只计算实际内容与其规范 asset identity                                                                                      | 不从 ArticleBindingTag、PostDraft/PostRevision 等普通扩展取值；仅改 TicketTag/排期/工作状态不改变内容 hash 或生成 Revision                                                       |
| 标签                         | TicketTag 是 Ticket 工作关系，仍引用同 Community 的 Post 标签词表                                                                        | 专用标签 Command 校验 workflowVersion 并维护 TicketTag；SaveDraft/Revision 不读写 ArticleBindingTag、普通 Draft/Revision tag 表或普通标签统计；发布不复制一套 TicketTag 内容快照 |
| 正文资源 refs                | **仅使用 ArticleAssetRef**，owner 为 body_draft_id XOR revision_id，asset 为同 Community 的 CommunityAsset                               | 按 [Assets V5](../../assets-hub/roadmap/revision-usage.md)通过 Assets.Refs 维护 refs/completeness、usage 和删除保护；不保留 TicketAssetRef 并行权威，不同步调用 provider 删除                        |
| CreateFromPost / EnsureDraft | 将来源正文和 refs 复制给新的 Ticket body Draft；从自身 Public 建工作区时复制自身 revision refs                                           | 复用稳定 CommunityAsset identity，不借用 Post 的 Draft/Revision owner。删除来源 Post 后 Ticket 的独立 refs 仍保护资源；只复制合法同 Community refs                               |
| Save/Publish/删除工作区      | Save 同事务替换 Draft-owned refs 与 completeness；Publish 同事务固化 revision-owned refs，再选择 Public；成功消费工作区只释放 Draft refs | 任一 body/ref/completeness 步骤失败则全部回滚；重新开 Draft 复制 refs，历史 Revision refs 不原地修改；Worker/Case 的内部 Draft refs 同样阻止误删资产，usage 读取仍走内部 Gate    |
| 普通 Article 副作用          | Ticket 不写 PostState、ArticleStats、ArticleBindingTag、普通计数/feed/搜索/mention 或普通文章通知                                        | Ticket 当前只接受标题、摘要、正文及其内容 refs；不开放普通 typed 字段和 cover 配置，传入不支持字段明确拒绝；Ticket 的工作关系和效果由专用 Command 负责                           |

旧 `TicketAssetRef` 的表、模型、`ticket_asset_revision_guard`、mutation/query 和删除保护消费者在 V2-2 移除；旧 refs 随第 7.2 节清空，不回填到新表。先验证 ArticleAssetRef 的 ownership、Community 校验、删除 guard、usage、Cleanup 对 `:ticket` 生效，再移除旧保护；V2-0 manifest 必须包含这些消费者。资产跨领域行为仍以 Assets 合同为准，不能仅删除旧表便声称接入完成。

**Assets 读取与过滤也属于适配出口。**当前 ArticleAssetRef 的 virtual thread、CommunityAsset.thread、Assets.Query 的 normalize_thread/thread_stats 依赖 `Threads.article_enums()`，usage_query 仍写 `draft_only`；Assets.Refs.copy_refs 还要求 source/target thread 相同。V2-0 逐项列出实际模型、Query/Refs、completeness/删除保护、上传入口、GraphQL enum/filter 和 usage 消费者，V2-1/2 按下表完成；不能以 refs 写入成功代替查询接入。

| 查询/保护面                                  | Ticket 目标合同                                                                                                                                                                                                                                                                   | 正反向验收                                                                                                                                                                              |
| -------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| thread 身份、enum 与 normalize_thread        | Asset 专属封闭取值显式包含 post/blog/changelog/doc/ticket；身份可复用 Threads.identity_enums，但不扩大 Config.threads()/Threads.article_enums 的普通 feed/publish 集合。ArticleAssetRef virtual thread、CommunityAsset.thread 及对应 GraphQL/上传输入一致                         | :ticket 与合法字符串可往返、空 Ticket 分组也可返回零；未知 thread 返回明确错误，不能被 normalize_thread 变 nil 而退化为全量查询；未知身份仍拒绝                                         |
| 资产列表过滤和 thread stats                  | 现有 asset filter.thread 与 CommunityAssetStats.by_thread 仍按 CommunityAsset.thread 的资产归属统计，支持 Ticket 上传归属。复用 Post 资产不改其 thread，也不增加 asset 行、storage/quota bytes                                                                                    | 新 Ticket 归属资产可筛选/计数；同一 Post 资产增加 Ticket refs 后资产归属计数和存储量不重复；过滤语义不偷偷变为使用者 thread                                                             |
| refs/usages/usage_summary/replacement_usages | ownership 从 body Draft/Revision 关联到真实 Article，DTO thread 能返回 ticket；内部使用/分组从这些有权限的使用行计算，不从资产归属推断。所有使用列表与摘要一致，相关 filter/DTO/GraphQL 接受 Ticket                                                                               | Draft User、Published/撤回 User、Worker/Case 的合法 refs 在内部 Used In/摘要可见；复用 Post 资产的 Ticket usage 仍标 ticket。分页/分组数一致，不因归属为 post 漏掉 Ticket 使用          |
| Lifecycle 与 Gate                            | Assets.Query 中 ArticleLifecycle/DocLifecycle 的 draft_only 全部改为 draft，保留 Doc branch scope；Ticket usage 经 Ticket 强类型内部 Gate，不能仅凭 Community read 权限泄露 Draft/Worker/Case。live/historical 是内容引用角色，不是公开权限；撤回后保留 Public 指针不授权公共读取 | 合法内部 actor 可读对应使用，普通/跨 Community actor 看不到 Ticket 私有标题、正文、locator 或使用摘要；public Gate 仍隐藏 Draft/受限 Ticket；无逐行 Gate/N+1，普通 Article/Doc 回归通过 |
| Refs 复制与 completeness                     | CreateFromPost 经 Ticket Content 调用已有事务内、显式授权的 owner-ref 克隆 primitive；允许同 Community 的 Post公开Revision→Ticket body Draft，并校验每条资源归属。保留现有通用 copy_refs 的同thread限制，不直接调用其 Post→Ticket 路径或全面放开跨thread复制                      | 同 Community 合法来源复制、Draft→Revision冻结及再次Ensure全部保留refs和completeness；跨Community、错误owner、未授权/隐藏来源和任一步失败均拒绝/回滚                                     |
| 删除 guard、usage completeness 与 Cleanup    | 权威保护检查全部受保护 ArticleAssetRef，包括读取者看不到的 Ticket Draft/Revision；completeness 未完成时不能按“可见usage为零”放行删除。释放工作区只释放对应refs，选中的Public Revision继续受保护                                                                                   | Draft User/Worker/Case、Public与保留Revision存在refs时资产删除失败；不具备Ticket权限的actor也不能因此误删资源；refs事务失败、completeness未完成、删来源Post和清工作区后的保护各有用例   |

R02/R08 应分别运行 Assets.Query 与 Assets.Refs 的 Ticket 正向/负向用例，并记录共享模型/GraphQL过滤及统计结果。新线程适配只能发生在明确的资产能力面，不能让 Ticket 自动进入普通 Article 发布、feed、计数或通用互动。

## 4. TicketSource 与首批 Post 规则

### 4.1 关联身份与最小字段

**TicketSource 是 Ticket 与一条来源信息之间的持久化关联。**一张 User Ticket 可以关联多个来源，同一来源也可以关联多张 User Ticket；同一 Ticket 与同一来源只保留一条关系。Worker/Case 继续通过已有 Ticket 内部关系组织工作，首批不直接建立 TicketSource。来源内容、权限和生命周期由来源资源拥有；Ticket 内容与来源内容各自独立，创建时复制内容不意味着后续自动同步编辑。

目标模型为 `CMS.Tickets.Model.Source`，表为 `cms.ticket_sources`。现有 `CMS.Model.TicketPost` / `cms.ticket_posts` **完整退役**：模型、表、查询、命令、GraphQL、约束、Activity 动作及消费者一起替换，不保留两套关联事实、旧入口别名、兼容读取或双写。第 7.2 节先清空旧关系，再按新结构重建，不回填旧关联。

| 字段          | 含义                        | 首批约束                                                               |
| ------------- | --------------------------- | ---------------------------------------------------------------------- |
| `id`          | 这次关联的身份              | UUID 主键；与来源 Post ID 区分，重新关联生成新 ID                      |
| `ticket_id`   | Ticket 的稳定 Article ID    | 非 null、FK；必须是具有唯一规范 Community binding 的 User Ticket       |
| `type`        | 来源类型                    | 非 null；Ecto `:post` / DB `post` / GraphQL `POST`，首批只接受这一个值 |
| `post_id`     | 来源 Post 的稳定 Article ID | 非 null、FK；必须为 Post，满足同 Community 和建立时公开可读约束        |
| `inserted_at` | 建立关联的时间              | UTC；Ecto `:utc_datetime`、migration 使用项目的 `timestamps()`         |
| `updated_at`  | 项目统一时间字段            | 同上；不作为内容或 workflow 的独立版本                                 |

**来源分类字段固定命名为 `type`。**`Ticket.type` 的 USER/WORKER/CASE 与 `TicketSource.type` 的 POST 属于不同对象、不同 enum。来源类型采用显式闭集，新增类型随实际接入的 schema/约束一起实施，不预建其他来源的空字段或通用参数袋。

基础约束包括：唯一 `(ticket_id, post_id)`；反向 `(post_id, ticket_id)` 索引；`type=post` check；两端 FK 与跨表 type/thread/Community guard。TicketSource 的 `ticket_id/type/post_id` 建立后不可原地替换，换来源须显式 unlink/link。Community 从 Ticket 的规范 binding 确定，不在关系里再保存一份 Community 权威。关联人、操作原因、触发入口和 commandId 使用 Activity/Receipt 记录。

### 4.2 建立与解除关联

目标入口为 `CMS.Tickets.Commands.LinkSource.execute` / `UnlinkSource.execute`，替换旧 `link_post/unlink_post` 命令、GraphQL mutation 及前端调用。LinkSource 明确提交 `type=POST` 和 `postId`；UnlinkSource 使用所属 Ticket 下的关联 ID。两者都携带 commandId 和 `expectedWorkflowVersion`，沿用 Command Receipt、Gate 与版本冲突合同，不增加来源版本。

CreateFromPost 在自己的创建事务内建立第一条 TicketSource，复用相同的来源校验与持久化 primitive，并一次提交 Ticket 内容、关系、Activity 和 Outbox；不嵌套调用另一个 LinkSource Command 或保留旧 TicketPost 写入路径。创建结果返回最终 workflowVersion。

| 动作          | 同一事务内的事实与效果意图                                                                                                                                                     |
| ------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| 建立关联      | 按第 4.5 节锁序加载、授权、校验两端；插入 TicketSource；按首批 Post 规则 reconcile；递增 workflowVersion、写 source_linked Activity 和 Outbox                                  |
| 解除关联      | 校验 Ticket 管理权限、版本与关联归属；捕获旧关联 ID、Post locator 和受影响集合；删除 TicketSource；按剩余 Post 关系 reconcile；递增版本、写 source_unlinked Activity 和 Outbox |
| Post 永久删除 | 原删除 Command 显式清除该 Post 的全部 TicketSource，按同一规则处理每个 Ticket，再删除 Post；不能靠 FK cascade 跳过状态/Activity/Outbox                                         |

重复建立已有关系或重复解除时，实际未变化就不重复递增版本、写 Activity 或生成效果；既有版本冲突与 Receipt 重放规则仍有效。任一步失败整笔事务回滚。解除关联不删除来源 Post，历史由 Activity 保留；重新关联是新关系，不复用已解除的关联 ID。Draft Ticket link 不自动发布，unlink 也不自动重新发布。

### 4.3 来源读取与反向查询

来源查询返回关联 ID、`type`、关联时间和当前可读取的 Post 摘要。标题、链接、公开编号来自 Post 当前内容及 binding，不复制为 TicketSource 的内容权威；创建时拷入 Ticket Draft 的内容由 Ticket 后续独立编辑。

GraphQL 来源对象的 `id: ID!` 是关联 ID，`type: TicketSourceType!` 使用独立 enum，当前只含 POST；与 Ticket.type 使用的 enum 分开。公开与内部来源字段按各自查询显式选择，不因 viewer 是管理员就把公开来源查询切换为内部结果。

| 查询                      | 范围与用途                                                                                                                   |
| ------------------------- | ---------------------------------------------------------------------------------------------------------------------------- |
| Ticket 公开来源列表       | 只返回通过 Article Gate 的关联 Post，供公开详情和卡片展示；来源计数按公开可见集合计算                                        |
| Ticket 内部来源列表       | 通过 ticket.read_internal 后返回完整关联及有权读取的来源状态/阻断原因，供 Workbench 管理；总持久化关系数与可见引用数明确区分 |
| Post 内部关联 Ticket 查询 | 返回该 Post 的内部关联 User Ticket，包含 Draft，用于管理弹窗已有工单提示                                                     |
| Post 公开 progress 查询   | 只聚合当前可公开的关联 User Ticket，沿用第 5.3 节读时计算；不承担内部去重提示                                                |

列表/反向查询采用分页或批量读取，不逐行 Gate；statsBatch 继续按最多 100 个 Post ID 分片。第 4.4 节降级判定使用持久化关系数，不能使用公开来源列表长度。

### 4.4 首批 Post 的 ReviewBlock 与发布规则

本节只规定 `TicketSource.type=:post` 的首批产品规则。模型扩展不改变已确认的 Post 发布/降级合同；其他来源接入时再确定各自的可见性、发布和删除行为，不把此处按 Post 关联数计算的规则推广为通用来源规则。

这里的“单 Post Ticket”按 **该 Ticket 在本次变更完成后仍存在的全部持久化 `TicketSource(type=:post)` 行数为 1** 判定；包含已被 ReviewBlock、Trash 或其他 Article Gate 条件隐藏的 Post，不按公开可见引用数计数。同一 Post 是否还关联其他 Ticket 不影响该 Ticket 的判断。ReviewBlock apply/end 不删关系行，所以前后行数相同；unlink/物理删除先改变关系，再按变更后的行数核对。所有影响同一 Ticket 的操作在锁内串行，避免并发 link/unlink 改变判定。

| 场景                                                        | 事件提交后的状态与公开投影                                                                                                                             | 解除限制 / 来源重新公开                                                                                                    |
| ----------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------ | -------------------------------------------------------------------------------------------------------------------------- |
| Ticket 关联多篇 Post，其中一篇隐藏                          | Ticket 保持 Published；只从公开 refs、聚合计数和该 Post 的公开 progress 中过滤隐藏 Post。其他公开 Post 继续显示 Ticket。                               | 被过滤引用自动回到公开投影；Ticket 发布状态不变。                                                                          |
| Ticket 仅关联一篇 Post，该 Post 隐藏                        | 同一事务执行 Ticket `Published -> Draft`，记录来源、Activity 和失效意图。公开 Ticket 与进展消失。                                                      | Ticket 仍为 Draft；管理员检查当前独立标题/摘要和公开更新后显式发布。                                                       |
| 多篇 Post 全部隐藏                                          | Ticket 仍为 Published，但公开 refs 与 Post 派生计数为 0；Ticket 自身内容仍须独立满足公开审核。                                                         | 各引用随各自 Post 恢复而返回。                                                                                             |
| Post Trash 或普通 Post 撤回为 Draft                         | 来源经 Article Gate 不公开；单关联 Ticket 转 Draft，多关联 Ticket 保持原发布状态并过滤来源。                                                           | Restore/重发只恢复来源；已转 Draft 的 Ticket 不自动发布。                                                                  |
| Community 从 public-readable 变为非公开                     | 先写新 Community 状态，再按同一来源规则 reconcile；单关联 Published Ticket 转 Draft，多关联保持 Published；整个 Community 的公开读取同时由 Gate 关闭。 | Community 恢复仅恢复 Gate/引用及缓存；单关联已 Draft 的 Ticket 仍需显式发布，多关联仍 Published 的 Ticket 可随 Gate 恢复。 |
| Post 永久删除或显式 unlink                                  | 先改 TicketSource，再按全部剩余行计数；零关联或唯一剩余来源隐藏时转 Draft，其他情况不自动发布。                                                        | 删除无自动恢复；重新 link 不自动发布。                                                                                     |
| Ticket 自身 `ai_review_hold`                                | 保持原 publicationState；若原为 Published，仅由 Gate 暂时隐藏。任何 active Ticket ReviewBlock 均阻止 PUBLIC Update 和公开通知。                        | 仍 Published 且所有限制都已结束时可随 Gate 恢复；原为 Draft 时继续 Draft，限制存在时 Publish 拒绝。                        |
| Ticket 自身 `human_review_hold/ai_suspect_hold/manual_hold` | Published Ticket 同事务转 Draft；原为 Draft 时保持。未知类型 fail closed，按需要人工审查的规则降级。                                                   | 解除限制不自动发布；全部限制结束且来源满足 Publish 条件后，预览并显式发布。                                                |

公开 Ticket 不得泄露被隐藏 Post 的标题、链接、原文片段、作者或从该 Post 派生的计数；内部工作台仍能按权限看到关联及 ReviewBlock 原因。Ticket 独立内容若复制或概括了违规 Post，必须走 **Ticket 自身的审核**，不能寄望于过滤引用解决内容泄露。创建关联时 Post 必须公开、Community 一致；后续审核隐藏只改变公开投影和上述单 Post 转换，不删除 TicketSource 事实。

**唯一来源降级规则**：若 Ticket 已是 Draft，保持 Draft；若仍 Published，持久化关联数为 0 时转 Draft；为 1 且唯一 Post 在 Ticket 所属 Community 不公开时转 Draft；为 2 及以上时不因 Post 可见性转 Draft，即使全部隐藏。关系变更、Post ReviewBlock/Trash/撤回和 Community public-readable 状态变化均执行此规则；**绝不自动重新发布已转 Draft 的 Ticket**。因此 A、B 都隐藏时仍 Published；随后 unlink A，剩下隐藏 B，则在 unlink 事务中转 Draft。反过来先 unlink A、再隐藏 B，最终也为 Draft。Post Restore、重发和 Community 恢复只恢复引用；先前自动转 Draft 的 Ticket 仍需显式发布。若恢复后最后一条关系被解除，Ticket 仍为 Draft。本版 User Ticket 不允许零关联发布。

**Draft User Ticket 的内部 link 允许**关联当前公开、同 Community 的 Post，且 link 不自动发布；公开“关联已有工单”选择器只列 Published。Publish 以提交时的持久化关系重查：零关联拒绝，唯一关联隐藏拒绝，**多关联也至少需要一篇当前可见 Post**；同时要求 Ticket 自身无活跃 ReviewBlock、当前 Draft 与全部将公开的 Update 已预览确认。已 Published 的多 Post Ticket 后来全部来源隐藏，仍保持 Published；这不授权在全部来源隐藏时执行一次新的 Publish。Draft 上 unlink 仍更新关系与 workflow 版本，不自动恢复发布。

Publish 的“无活跃 ReviewBlock”指锁内校验时的现存限制；选定新 revision 后的首次送审也在该事务内完成，新产生的限制立即按本节处理，不先提交一次可读内容再补审核。若产生 ai_review_hold，最终可为 Published 但 Gate 隐藏、无公开通知；若产生其他需人工审查的限制，则最终为 Draft 并保留工作区。first_published_at 记录首次已提交的发布事实，不承诺曾有外部请求实际读到内容；最终工作区/状态与版本由 Command 结果返回。

**Community binding 移动/解除的硬约束**：只要一个 Post 存在任意持久化 `TicketSource(type=:post)` 关联，无论 Ticket 是 Draft/Published、Post 当前是否被审核隐藏，也无论待移动/解除的是该 Post 的哪一个 Community binding，Post 的 `move` 与 `unmirror` 都必须拒绝，不能隐式 unlink 或让 TicketSource 指向缺失/跨 Community 的 binding。Ticket 自身仍禁止普通 Article 的 move/unmirror；其唯一规范 binding 另受原有约束保护。当前 `BindingPersist.ensure_no_ticket_link` 和旧 `article_binding_ticket_post_guard` 只检查**待变更来源 Community** 的 TicketPost 关联；V2 须以 `article_binding_ticket_source_guard` 查询新表并扩大保护范围，旧迁移文件不改写。若未来允许移动已关联 Post，须另立合同，明确同一事务中的显式 unlink、上述降级规则、编号/Community 归属和 Ticket/Post 缓存失效；本版不开放。

### 4.5 事务入口、锁序与数据库写权限

事务入口与复用边界固定如下：

- 人工审核由现有 `CMS.Review.Commands.Decide.execute` 的 `change` 持有事务；recheck 的首次限制由 `CMS.Review.Commands.Recheck.execute` 持有事务；发布/编辑时的首次送审由对应 Article Publish/Edit Command 持有事务。AI 结果由 `CMS.Review.Requests.run_current` 经 `CMS.Review.apply_result_internal` 调用 `CMS.Review.Commands.ApplyResult.execute`，由该内部系统 Command 持有事务并在 `change` 调用 `CMS.Review.Results.apply_in_transaction`。以 review request ID、当前请求校验与 applied 标记保证重试幂等；Requests 不另开结果应用事务。`Review.Target` 与 Gate Loader 均在 Article 锁前取得全部 binding Community 的 admission。
- 上述 Command 经 `CMS.Review.Restrictions` 在已有事务内调用 `CMS.ReviewBlocks.apply/end_blocks`；目标是 Post 时调用唯一的 **`CMS.Tickets.PostVisibility.reconcile_in_transaction`**。目标是 Ticket 自身时调用 **`CMS.Tickets.Publication.reconcile_restrictions_in_transaction`**，与 MoveToDraft 共用 ArticleLifecycle 转换、EnsureDraft、Activity 和 cache primitive；不调用工作状态 `Tickets.Lifecycle` 改发布状态。Review 层只编排，不持有第二份降级或缓存规则。`ReviewBlocks` 不再直接调用 `CMS.Tickets.Commands.Mutate.hold_linked_to_post`、Ticket cache 或其他 Ticket 模块；`Articles.Lifecycle.apply_review_block/end_review_blocks` 的直通入口必须改为该编排或移除，不能绕过 Ticket 处理。Ticket 自身限制 apply/end 即使只影响 Gate，也必须写第 5.2 节效果。
- Post Trash 由 `CMS.Articles.Commands.Trash` 的 `change` 持有事务；Restore 由 `CMS.Articles.Commands.RestoreTrashed` 持有事务；永久删除由 `CMS.Articles.Commands.PermanentlyDeleteTrashed` 持有事务。三者调用共享的 **`CMS.Tickets.PostVisibility.reconcile_in_transaction`**（新增 Ticket 领域函数），与 Review 层使用同一降级规则。Trash/Restore 要先写入目标 ArticleLifecycle/trash 事实，再在同一事务按新状态 reconcile；不能在旧公开状态下预判。永久删除先在同一事务显式清理 TicketSource、核对关联数和记录 Outbox，再删除 Post；不能仅依靠 FK cascade。`Tickets.Commands.LinkSource/UnlinkSource` 先变更关系行，再在自己的事务中 reconcile。
- 普通 Post 发布、重发或 Published→Draft 的 Article Command 也在写完公开事实后接上述 reconcile；不能只清 Article 缓存。状态仍 public-readable（例如普通 Article archive）的转换不强制降级，但公开投影变更仍写缓存意图。
- Community 状态矩阵唯一来源是 [Community Lifecycle](../lifecycle/contract.md) 的 `readable_states(:public)`。所有可能改变该判定的 Community Command、Blocker apply/end、系统 reconcile 和销毁 workflow 都经同一事务编排：锁定 Community Lifecycle、写入新状态后，若 public-readable 判定改变，调用 **`Tickets.PostVisibility.reconcile_community_in_transaction`**。该批量函数从全部持久化关系枚举本 Community 的 User Ticket，按同一个 reconcile 规则执行；来源可见性通过组合 Article Gate 的批量 query 求值，不逐行 Gate 查询。Community Lifecycle 模块仍只拥有自身状态，不直接依赖 Ticket；事务所有者负责跨领域调用、Ticket Activity 与 Outbox。恢复时不发布 Draft Ticket；`active ↔ read_only` 不改变 public-readable 判定，不作来源降级。
- Post binding 的 `move/unmirror` 由 `CMS.Articles.Commands.Move/Unmirror` 的现有事务边界负责，在 `BindingPersist` 检查所有持久化 TicketSource 关系；存在关联时命令和数据库 trigger 均拒绝，事务不写 Ticket 状态或 Outbox。显式 unlink 成功后才可重试 move/unmirror；unlink 自身按上述降级与失效规则执行。
- 全局锁序为 **Community Lifecycle（按 Community ID）→ Post Article/Lifecycle（按 Post ID）→ Post ReviewBlock → Ticket Article/Lifecycle/State（按 Ticket ID）→ TicketSource 写入**。普通 Post/Ticket Command 在锁 Article 前取得涉及 Community Lifecycle 的 admission `FOR SHARE`；改变 Community 状态的所有者直接取 `FOR UPDATE`，不得持有 Post/Ticket 锁后升级 Community 锁。Community 批量 reconcile 持有 Community 写锁后，按序锁定全部受影响 Post、Ticket，再执行唯一降级规则；Ticket 自身审核/内容动作不需要 Post 写锁时直接从 Community 锁进入 Ticket 锁，后续不得反向等待 Post。审核路径在 Post 锁后锁/写 ReviewBlock；Trash/Restore 与 link/unlink 不锁 ReviewBlock。
- Ticket Publish 先读取关联/Community 集合用于按序预锁，再锁**全部当前关联 Post**及 Ticket，锁后重读集合；关系或 Community 集合变化则整笔事务重试，不能持有 Ticket 锁补锁另一篇 Post。全局 Post 审核覆盖多个 Community 时同样先按序预锁相关 Community 并重读 binding 集合。关系计数、来源可见性和版本复查在 Ticket 锁下完成。V2-0 必须核对现有 Gate Loader 是否提前持有相反顺序的锁，并用并发原型验证 Community 隐藏/恢复、Post 审核和 Publish/link/unlink；不能仅在新函数内部调换顺序。
- Community 变为非公开的状态、全部必要 Ticket 降级、Activity 与 Outbox 必须同事务提交；恢复同样写覆盖其范围的缓存意图。按真实 Ticket 数量测量锁时间，规模过大时 V2-0 需先评审保持 Community 非公开直至批量处理完成的 workflow；不得先恢复公开再异步降级，也不得提交部分 Ticket 后宣称该 Community 转换完成。

数据库 `ticket_source_scope_guard` 的 INSERT/键 UPDATE 必须取得相同 Community admission 与 Post→Ticket 锁，并允许内部 Draft User Ticket 关联公开 Post。binding guard 与关系插入必须协调同一 Post 锁；直接 SQL binding 变更与 link 并发也要验证，不能靠一次无锁 EXISTS 保证硬约束。关系删除采用**独立写入角色**：普通运行时 DB role 无 `ticket_sources` DELETE/键 UPDATE 权限；`CMS.Tickets.Commands.UnlinkSource` 与 Post 永久删除 Command 使用仅在这些 Command 配置的 `cms_ticket_write` 连接，整笔 Gate/Lifecycle/Persist/Activity/Outbox 事务使用**同一连接**，不跨 Repo 拼事务。Post 物理删除须先显式 unlink/reconcile，FK 改为限制直接 cascade；不能以级联删除绕过效果。直接 SQL 负向测试使用普通运行时角色验证 DELETE/键 UPDATE 被拒绝，并用受控写入角色验证 FK/trigger 不能被绕过；拥有写入角色的受控 Command 完成全套事实。超级用户维护操作不属于产品合同。角色/单连接、Community admission 和 trigger 锁序原型是 V2-0 出口，任一无法落地则不得进入 V2-3 切换。

apply 的单 Post 转 Draft、Activity 和缓存 Outbox 必须与 ReviewBlock 写入同一事务；多 Post 的引用过滤和缓存 Outbox 也在同一事务落意图。end/restore 时为恢复引用写入缓存失效；已转 Draft 的 Ticket 不自动发布。原有“任一 Post 不公开就 hold 全 Ticket”的旁路全部移除。

### 4.6 后续来源与外部集成的边界

以下仅记录扩展场景，不属于本轮实现或已冻结的渠道产品合同。首批闭集仍只有 POST；新增类型时再确定目标身份、FK/约束、读取授权、公开引用、状态变更与删除行为。通过 Bot/Agent 创建 Post 后再关联 Ticket，TicketSource.type 仍为 POST，接入入口记录于共享 Activity 上下文。

| 场景                                           | 后续接入方向                                                                                                                            | 本轮边界                                                                              |
| ---------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------- |
| Comment，包括 Article 选中文字后提交的 Comment | Ticket 关联 Comment，选区锚点与父 Article 上下文由 Comment 拥有；Comment 上的 Ticket 引用按公开展示方向考虑                             | 展示细节、权限及父 Article 变化后的行为接入时确定，不新增另一种选区来源类型           |
| Survey                                         | 具体响应 SurveyResponse 作为候选来源粒度，Survey 本身提供上下文                                                                         | 不预建 Survey 模型、字段、发布或通知规则                                              |
| Email、IM、Agent 对话                          | Conversation 的消息或会话片段作为候选粒度，渠道由对应资源/集成维护                                                                      | 不预定转录内容、参与者、回复地址和可见性合同，也不要求这些资源全部成为 Article thread |
| Gong 等客户通话工具                            | 从通话/转录提取反馈并关联 Ticket，保留来源上下文；参考 [Gong 集成](https://help.featurebase.app/help/articles/2512395-gong-integration) | 不新增独立通话来源模型或 AI 提取流程                                                  |
| Linear 等 issue tracker                        | 关联外部执行事项、同步状态等；参考 [Linear 集成](https://help.featurebase.app/help/articles/6970004-linear-integration)                 | 外部执行关联是否属于 TicketSource、同步方向/映射/冲突规则，实际接入时再定             |
| 飞书、IM、支持 @bot 的文档平台                 | 从原位置创建/查询/关联/更新 Ticket，接收异步进展回复                                                                                    | 协议入口由统一接入层负责；Bot 不是预设的来源类型                                      |

外部 Issue、应用内反馈、访谈记录、测试缺陷、错误告警、人工事项等当前可由 Post 承载，无需逐项增加来源类型。收集来源、外部任务同步和交互入口可由同一平台同时提供，具体集成按实际能力实现。保持明确模块与函数边界，不引入运行时插件注册中心、通用规则引擎或可配置来源工作流。

未来可在 Ticket 变更后按模板回复原邮件线程、IM 会话或其他原始位置；模板、目的地、启用条件、投递记录属于对应集成。来源条数、反馈用户数和 Post 投票数分别统计；来源关联不自动授权通知所有参与者。上述渠道的发布资格、审核降级和同步冲突规则留待接入时评审，不因本节改变第 4.4 节 Post 合同。

## 5. 效果、缓存与界面

### 5.1 Activity 与 Workbench 历史

新增 `GroupherServer.Activity.Ticket`、`GroupherServer.Activity.Model.TicketLog` 和 `activity.ticket_logs`，接入 `Activity.Artiment` 的封闭 handler。动作至少包括 `created`、`published`、`moved_to_draft`、`work_status_changed`、`source_linked`、`source_unlinked`、`public_update_published`、`public_update_superseded`；来源动作替换旧 post_linked/post_unlinked 命名，不保留别名。手动内容 Draft 自动保存不逐次写 Activity；公开内容发布记录 revision。状态动作的受约束 payload 保存 `from/to`、reason；来源动作保存 `ticket_source_id`、`source_type` 与首批 `post_id`，解除后仍可审计。共用字段保存 user/system actor、source、`operation_ref=commandId`、`event_ref`、时间与 Community；共用 source 表示操作入口上下文，与 TicketSource 关联身份区分。通知引用 Activity event_ref 或 PUBLIC Update ID，不引用 TicketEvent。

PUBLIC Update 的 Activity 与 TicketUpdate、workflowVersion、通知及缓存 Outbox 在同一个现有 Command 事务中写入。普通公开进展追加一条 `public_update_published`，payload 为 `{update_id}`；修正只追加一条 `public_update_superseded`，payload 为 `{update_id, supersedes_id}`，引用新 Update 和被替代的旧 Update，不再额外写发布事件、不复制正文。INTERNAL Update 不写这两类公开进展动作。User/Worker/Case 创建都在新 Ticket 自己的 stream 写一条 `created`；Worker 的创建记录不能只落在父 User Ticket。所有事件沿用 actor、Community 和 `operation_ref=commandId`；同 commandId 重试不重复写入，Activity 失败须回滚领域写入、版本及效果意图。

数据库动作闭集通过新增 `20261102090000_align_ticket_activity_actions.exs` 对齐，不修改已执行的创建迁移。迁移锁内发现旧 `update_added/update_superseded` 记录则拒绝升级，留待独立历史核查；不改写 append-only 记录，也不从现有 Update 补造遗漏历史。回滚若存在新动作记录同样拒绝。当前代码和数据库均不接受旧动作别名。

需要消费所有 PUBLIC Update 的消费者必须同时处理 `public_update_published` 和 `public_update_superseded`；不能假设每个新公开 Update 都有 published 动作。当前通知按 TicketUpdate 写 Outbox，不依赖这两个 Activity 动作触发，不应另外订阅它们重复通知。改变修正事件数量或语义须先修改本合同及消费者测试。

#### Activity 动作迁移部署清单

以下步骤针对 `20261102090000`，不能替代第 7.2 节的数据切换清单；当前授权与执行证据仅限本地/测试库。部署目标库的计数、迁移版本和恢复验证必须单独记录，不能沿用本地零行结果。

1. 在目标库只读预检并记录下列计数、目标环境、执行时间及当前 migration version。预先确定失败后的恢复方案，保留可验证的快照；不得删除或重命名旧 Activity 以强行通过迁移。

   ```sql
   SELECT
     count(*) FILTER (WHERE action IN ('update_added', 'update_superseded')) AS legacy_actions,
     count(*) FILTER (WHERE action IN ('public_update_published', 'public_update_superseded')) AS current_actions
   FROM activity.ticket_logs;

   SELECT max(version) AS migration_version,
     coalesce(bool_or(version = 20261102090000), false) AS activity_actions_migration_applied
   FROM public.schema_migrations;

   SELECT conname, pg_get_constraintdef(oid), convalidated
   FROM pg_constraint
   WHERE conrelid = 'activity.ticket_logs'::regclass
     AND conname = 'ticket_logs_action_check';
   ```

2. 升级前停止所有 Ticket 写入口及可能写入 Ticket Activity 的后台任务，等待在途事务结束，再次执行计数。只有 `legacy_actions = 0` 才可执行升级；非零则停止发布并独立核查历史。应用侧停写覆盖迁移结束到新版本启动之间的窗口；迁移本身在同一 DDL 事务内取得表锁、检查数据并替换 CHECK，防止检查与 DDL 之间出现竞态。
3. 完成 migration 后验证 `activity.ticket_logs` 的 `ticket_logs_action_check` 对公开进展仅接受新动作名、其他动作保持原闭集，再启动新应用，验证 PUBLIC 追加、修正和内部历史读取，最后恢复写入。记录实际迁移版本、约束和 smoke 结果。
4. 数据库回滚前同样停写并重新计数；只有 `current_actions = 0` 才可回滚此 migration，旧动作会阻止升级，新动作会阻止回滚。任一失败都应中止发布流程、核对数据及约束，不能绕过保护继续启动不兼容应用。
5. 一旦产生新动作，默认采用向前修复。旧应用的 Ecto.Enum 不认识新动作，单独回退应用也可能使历史读取失败；若需回退应用，须事先准备并验证能读取新动作、写入符合当前 CHECK 的回退版本。不能把应用回退等同于数据库可回滚，也不能为回退改写 append-only 历史。

`activity_migration_test.exs` 在测试库事务内执行真实 migration 的 up/down：分别验证两种旧动作阻止升级、两种新动作阻止回滚，失败后日志全行及数据库约束不变；无不兼容动作时往返成功且动作约束随方向切换。测试不更改 `schema_migrations`，不代表目标环境已完成部署。

Ticket Activity 的动作仅供**内部历史**，不注册 `article_log` / `community_log` 公开 surface；Workbench 通过 `ticket.read_internal` Gate 后按 `(occurred_at, record_sequence)` 分页读取。TicketEvent 表、模型、GraphQL `events` 和写入口直接删除；不回填旧事件、不合并读取旧表。普通 Article 首次发布也补 `published` Activity，发布后撤回补 `moved_to_draft`，但“是否曾发布”的状态判断以 `ArticleLifecycle.first_published_at` 为准。

### 5.2 浏览器与 CDN 失效

| 已提交事件                                                            | Ticket 公共标签                                                                       | Post 公共标签                                                                    | 浏览器查询                                                                                               |
| --------------------------------------------------------------------- | ------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------- |
| Ticket 创建/发布/转 Draft、公开内容或工作状态/Update 变化             | 所属 `ticket_list`、该 Ticket `ticket_detail`                                         | 所有关联 Post 的 list/detail（公开 progress 可能变化）                           | Ticket board/detail、相关 Post progress/detail/list                                                      |
| Ticket 自身 ReviewBlock apply/end，包括仍 Published 的 ai_review_hold | 所属 `ticket_list`、该 Ticket `ticket_detail`                                         | 所有关联 Post 的 list/detail（Ticket progress 随 Gate 隐藏/恢复）                | 内部审核状态/版本、Ticket board/detail、相关 Post progress/detail/list                                   |
| TicketSource link/unlink                                              | 所属 `ticket_list/detail`                                                             | 变更前后受影响 Post 的 list/detail                                               | Ticket refs/stats、相关 Post progress/detail/list                                                        |
| Post ReviewBlock、Trash/Restore、可见性或标题/公开内容变化            | 引用该 Post 的 Ticket `ticket_list/detail`，即使 Ticket 仍 Published                  | 该 Post list/detail                                                              | Ticket board/detail/refs/stats、Post detail/list/progress                                                |
| Post 永久删除                                                         | 删除前捕获的全部关联 Ticket `ticket_list/detail`；按删除后关系数合并自动 Draft 的效果 | 被删 Post 的旧 list/detail，以及受影响 Ticket 在删除前后关联 Post 的 list/detail | 被删 Post detail/list/progress、Ticket board/detail/refs/stats 与剩余 Post progress；移除失效 stats refs |
| Community lifecycle 失效/恢复                                         | 该 Community 的 Ticket list 与全部 detail，或覆盖同范围的 Community 公共 tag          | 该 Community 的 Post list 与全部 detail，或覆盖同范围的 Community 公共 tag       | 对应 Community 下所有公开查询                                                                            |
| Post 互动/评论改变 SSR 聚合计数                                       | 引用该 Post 的 Ticket `ticket_list/detail`                                            | Post 自身现有统计/评论标签                                                       | stats batch 与已挂载 Ticket 卡片                                                                         |

Ticket 页面继续有独立 `ticket_list`/`ticket_detail` 标签；这**不免除** Ticket 变化对 Post 标签的 purge。任一来源事件若使 Ticket 转 Draft，必须同时执行第一行的全部关联 Post 效果；不能只清事件目标 Post。删除/unlink 前捕获旧 locator、Ticket ID 与关联集合，使用变更前后集合的并集生成意图；提交后不再从已删除关系反查目标。Community 级事件必须确认 SSR 实际附带覆盖标签，否则枚举详情标签。所有 durable purge 意图在领域事务中写 Outbox，按标签去重、失败可重试；浏览器 query 失效与 CDN purge 分别验收。`useKanbanTickets`、Workbench、Post 管理弹窗与公开页面使用同一 query key 合同。

跨 Context 调用只进入 `PublicCache` facade，不直接使用 `PublicCache.Tags` 或 `PublicCache.DeliveryConfig`；缺少的能力由 PublicCache 公开边界提供。Ticket cache/notification 意图由对应 Effects owner 写 CMS.Outbox，Workflow 负责投递。R10/R11 同时验证这些结构门禁，不以缓存标签结果正确替代调用边界。

- 计数：只累计当下可见的关联 Post；SSR board 和详情的 `statsBatch` 都按最多 100 个 ID 分片，去重后求和，所有分片加入 hydration。超过 100 个引用不能使详情失败。
- 发布 UI：先 EnsureDraft/保存，再展示**即将公开的 revision** 的标题、摘要、正文、可见来源和将恢复的全部 PUBLIC Update；管理员确认后发布。未保存编辑不能偷偷使用旧 revision。Draft 或存在任何 active Ticket ReviewBlock 时，禁用 PUBLIC Update 并说明原因；INTERNAL Update 仍按内部 Gate/版本合同处理。
- Post 管理弹窗使用内部关联查询显示已有 Ticket，包含 Draft Ticket；公开 `postProgress` 不能承担内部去重提示。公开“关联已有工单”选择器不列 Draft，内部工作台可向 Draft Ticket link 公开 Post。
- 通知是效果：`tickets/effects/notifications.ex` 决定可见关联 Post 的作者/公开评论参与者与去重；`tickets/effects/cache.ex` 生成失效意图；`outbox/workflow/ticket.ex` 投递。公开通知入 Outbox 和投递时都检查 Ticket 为 Published User、其 Community 可公开且 Ticket 自身无任何 active ReviewBlock（包括 ai_review_hold）；投递时还重查来源 Post public scope。隐藏 Post 不参与收件人或内容。条件不满足的公开通知意图记为已抑制，不在解除限制/重发时补发；正常显式重发可产生自己的新通知 source。审核限制 apply/end 仅写审计/缓存效果，不发送公开审核原因通知。

### 5.3 首批异步联动：相关 Post 的处理进度

Ticket Command 在事务内提交工作状态、来源关联、必要的发布降级、Activity 和 Outbox 意图；提交后由已有 CMS Outbox/Workflow 异步处理关联 Post 的进度展示刷新、缓存失效和符合资格的通知。发布资格与 ReviewBlock reconcile 仍按第 4 节同步提交，不能延迟到异步消费者才撤回公开资格。

浏览器在已确认命令后按第 5.2 节失效对应 query key；Outbox 负责 durable cache/notification 效果。首批沿用现有查询刷新机制，不把新增浏览器推送通道作为该闭环的前提。

Post progress 继续从当下可公开的关联 User Ticket 读时批量聚合，不写 PostState、ArticlePublic 或新的持久化进度表。所谓“同步状态给 Post”指刷新这个投影及其消费面，Ticket 工作状态仍是唯一事实源。

| 当前可公开的关联 User Ticket         | Post 进度    |
| ------------------------------------ | ------------ |
| 无关联                               | null，无进度 |
| 全部 TODO                            | TODO         |
| 全部 DONE                            | DONE         |
| 其余组合，包括只有 WIP 或 TODO + WIP | WIP          |

结果同时返回 completed/total 和 Ticket 公开标题、编号/链接、状态；Case/Worker 不直接参与聚合。来源 link/unlink、Ticket 工作状态、公开内容/可见性和审核资格变化均失效相关 Post 的 progress/detail/list 消费面。Post 互动/评论反向失效 Ticket 聚合计数，沿用第 5.2 节矩阵。

消费者按事件与效果目标幂等、可重试；旧事件延迟到达时读取当前事实或仅执行失效，不能把 Post 展示回写成旧状态。unlink/删除的旧 locator 在原事务中捕获，失效覆盖变更前后集合；通知投递时重查当前关联和资格。首批不建设外部渠道的同步配置或投递实现。

## 6. 建议的模块落点

以下是目标职责与命名。目标模型没有 `TicketEvent`，也没有第二套 Ticket 公开状态或内容指针。

```text
backend/api/lib/groupher_server/
├── activity/
│   ├── ticket.ex                    # 内部 Ticket Activity 合同
│   └── model/ticket_log.ex          # activity.ticket_logs
└── cms/
    ├── articles/
    │   ├── lifecycle.ex             # 共享发布 Lifecycle
    │   ├── draft/                   # 共享可变工作区
    │   ├── revision/                # 共享不可变内容版本
    │   └── public.ex                # 共享公开 revision 选择
    ├── gate/
    │   ├── context/scope/ticket.ex
    │   └── scope/
    │       ├── article.ex           # 基础公开 scope，不引用 Ticket
    │       └── ticket.ex            # 在 Article scope 上追加 Ticket 条件
    ├── review/restrictions.ex       # ReviewBlock 与 Ticket 的事务编排；不复制降级规则
    ├── tickets.ex                   # public facade
    ├── tickets/
    │   ├── model/
    │   │   └── source.ex             # CMS.Tickets.Model.Source，cms.ticket_sources
    │   ├── lifecycle.ex             # TODO/WIP/DONE、OPEN/RESOLVED
    │   ├── persist.ex               # 事务内事实与效果编排，不拥有 Gate/事务/命令身份
    │   ├── publication.ex           # 预览锚点与审核限制编排入口
    │   ├── content.ex               # 通用无 typed extension 内容与 Assets.Refs 适配
    │   ├── post_visibility.ex       # 首批 Post 来源的唯一可见性/降级规则
    │   ├── commands/
    │   │   ├── create_from_post.ex
    │   │   ├── ensure_draft.ex
    │   │   ├── save_draft.ex
    │   │   ├── publish.ex
    │   │   ├── move_to_draft.ex
    │   │   ├── transition.ex
    │   │   ├── link_source.ex
    │   │   └── unlink_source.ex
    │   ├── query.ex                  # 组合 Gate 与关系的读模型
    │   ├── effects/
    │   │   ├── cache.ex
    │   │   └── notifications.ex
    │   └── error_cat.ex
    └── outbox/workflow/ticket.ex
```

当前关系模型沿用 `cms/model/ticket_*.ex`，只有来源模型位于 `cms/tickets/model/source.ex`。19 个具体 Command 各自声明唯一的 `ticket_<action>` Receipt operation；`MutationConfirmation` 显式列出支持集合，IntentCodec 逐项登记。facade 清单必须检查真实 `execute` 入口，pipeline contracts 与 command graph 均为必跑门禁，不以出现 `use CommandPipeline` 代替。共享 Draft/Revision 的内容 primitive 分别为 `create_content_loaded/update_content_loaded/copy_public_content_loaded/delete_content_workspace` 和 `Revision.Persist.create_content`，普通 typed/tag 编排保留在原入口。

## 7. 可执行迁移顺序

首批文件级改造入口（目标路径按第 6 节确定，新增迁移文件另列）：

| 当前入口                                                                                                                                                                                                                                  | 必须完成的调整                                                                                                                                                                                                                         |
| ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `cms/articles/lifecycle.ex`、`cms/model/{article_lifecycle,trashed_article,doc_lifecycle}.ex`、`cms/docs/lifecycle.ex`、`cms/articles/draft/store.ex`、`cms/articles/revision/persist.ex`、Articles Public 与普通 Article Publish/Effects | 统一 draft 名称、首次时间 DB guard 与撤回效果；从 typed/tag/cover orchestration 提取无扩展的基础内容 primitive，经 Tickets.Content 适配，不能直接把 Ticket 传入现有 Store/Revision 的整条流程。                                        |
| `activity/{artiment,ticket}.ex`、`activity/model/ticket_log.ex`、普通 Article Activity handler/Effects                                                                                                                                    | 增加 Ticket 内部 Activity、普通 Article 首发/撤回事件和 Workbench 读取；直接删除 TicketEvent 模型/表/写入。                                                                                                                            |
| `cms/model/{ticket_state,ticket_update}.ex`、`cms/tickets/commands/*.ex`、`cms/tickets/{persist,lifecycle,query,publication}.ex`                                                                                                          | State 去公开状态与内容指针；Ticket Lifecycle 承接工作转换、Publication 复用 ArticleLifecycle；EnsureDraft 闭合首次编辑；清理 Update.event_id；Query 改 Draft/Public 内容读模型与双索引搜索。                                           |
| `cms/model/ticket_post.ex`、Ticket link_post/unlink_post 的 facade/Command/schema/resolver、Post refs/progress/内部反查及前端消费者                                                                                                       | 完整替换为 TicketSource / cms.ticket_sources、LinkSource/UnlinkSource 与 source_linked/source_unlinked；目标模型路径 tickets/model/source.ex，来源字段统一 type；按第 4.1–4.3 节同步 FK/check/索引、查询及 DTO，不保留旧表/入口/别名。 |
| `cms/tickets/content.ex`（新增）、`cms/model/{ticket_asset_ref,article_asset_ref,community_asset,ticket_tag,ticket_facet}.ex`、`cms/assets/{refs,query,completeness}.ex` 与删除保护/Cleanup、GraphQL/上传消费者                           | 共享无typed内容；TicketTag/Facet保持工作关系；ArticleAssetRef统一写读，Asset专属thread enum/filter/stats接受Ticket，usage改draft/内部Gate；受控Post→Ticket refs克隆、ownership/completeness/删除保护和Query/Refs正负向一起验收。       |
| `cms/gate/scope/ticket.ex`、`cms/gate/context/scope/ticket.ex`、`cms/tickets/public_posts.ex`                                                                                                                                             | Ticket scope 组合 Article scope；公开 Post refs 经 Article Gate 过滤；内部 Draft 依权限可读。                                                                                                                                          |
| `cms/review/commands/{decide,recheck,apply_result}.ex`、`cms/review/{requests,results,decisions,request_submission,restrictions}.ex`、`cms/review_blocks.ex`                                                                              | 所有 ReviewBlock apply/end 进入 Review 编排；唯一降级规则由 `CMS.Tickets.PostVisibility` 提供，Article ReviewBlocks 不依赖 Ticket。                                                                                                    |
| `cms/articles/commands/{trash,restore_trashed,permanently_delete_trashed}.ex`、`cms/articles/trash.ex`、`cms/tickets/post_visibility.ex`、`cms/tickets/effects/{cache,notifications}.ex`、`cms/outbox/workflow/ticket.ex`                 | Post 公开性、关系降级与 Outbox 原子化；补 Community lifecycle、Post 内容/标题变化的缓存入口。                                                                                                                                          |
| `cms/communities/lifecycle.ex`、`cms/communities/commands/`、改变 Community Blocker/状态的领域 workflow 和系统入口                                                                                                                        | 盘点改变 public-readable 判定的全部入口；由原事务所有者编排批量 Ticket reconcile 与缓存，Lifecycle 不导入 Ticket；Community→Post→Ticket 锁序由 Gate admission 一并遵守。                                                               |
| `cms/articles/binding_persist.ex`、`cms/articles/commands/{move,unmirror}.ex`、旧 TicketPost trigger/ACL 与目标 TicketSource guard                                                                                                        | 旧 guard/ACL 依赖与旧表一起退役，新 guard 查询 ticket_sources；任一持久化 Post 关联存在时拒绝移动/解除任何 binding；直接关系 DELETE/键 UPDATE 的数据库角色与受控写入口按第 4 节落地。                                                  |
| Ticket GraphQL schema/resolver、`frontend/core/unit/DsbThread/Kanban/TicketWorkbench.tsx`、`frontend/core/unit/DsbThread/CMS/Posts/TicketActionsModal.tsx`、Community Ticket SSR route                                                    | 三个版本字段、Draft/Public 内容、TicketSourceType（仅 POST）及来源 DTO、LinkSource/UnlinkSource；预览全部公开 Update、内部关联提示、缓存与 stats 分片。                                                                                |

上表后端路径相对 `backend/api/lib/groupher_server/`，前端路径相对仓库根目录。数据库目标结构使用新增 migration 建立，不修改已执行历史 migration；不编写旧业务数据回填或兼容读取。Draft/Public 是不同内容投影，不是旧/新实现双读。第 7.1 节矩阵与 [V2 实施追踪](roadmap/inventory.md#v2-实施追踪)必须逐项补齐实际 migration、测试及 cache tag 消费者，不应只改表中入口。

以下阶段表保留实施批次和验收门槛，具体代码完成状态以 [R01–R12 实施追踪](roadmap/inventory.md#v2-实施追踪)中的本轮结果为准；本地代码与测试库演练已完成，部署环境切换和外部 smoke 不属于本轮范围。

| 阶段                   | 具体改造                                                                                                                                                                                                                                                                                          | 完成门槛                                                                                                                                                                                                                        |
| ---------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| V2-0 合同冻结与可行性  | 冻结状态/API/效果、TicketPost→TicketSource完整替换及首批POST范围、trigger/FK与全量重建范围，显式枚举TicketFacet及内部筛选投影；盘点Assets.Query/Refs的thread、Lifecycle、Gate、复制/保护消费者及Community/Review入口；验证锁序及角色事务。                                                        | 实际表/派生面/资产读写清单及旧关系全部消费者齐备，TicketFacet清理条件与验证查询已确定；Content/refs克隆边界冻结，角色/admission/Community并发原型通过；其他来源规则保持待定，不能只凭文档通过。                                 |
| V2-1 Article 基础      | 两类Lifecycle/Trash改draft，含Assets.Query usage谓词；增加first_published_at DBguard/check；提取内容/refs primitive，明确Asset专属thread身份及普通thread集合隔离。                                                                                                                                | 时间SQL正负向、普通Article/Doc typed/tag/asset回归通过；Assets模型/enum/normalize可表达Ticket，未知thread不放宽filter；Article模块不导入Ticket。                                                                                |
| V2-2 Ticket 内容与历史 | 建Activity/Lifecycle/Publication/Content/EnsureDraft及TicketSource新模型/表；无typed内容、TicketTag工作关系；ArticleAssetRef统一写读，落实第3.6节Assets.Query/Refs、Gate、统计/completeness/删除保护；清理旧Event/字段/refs和TicketPost结构。                                                     | 真正thread=ticket内容全流程及Query/Refs正负向通过；Source只接受POST，旧表/模型无消费者；无普通typed/tag行；资产归属统计与Ticket使用不混淆，Draft/Worker/Case使用不泄露；版本/nullable/DDL/回滚证据完整。                        |
| V2-3 关系、审核与缓存  | LinkSource/UnlinkSource、Review/AI、普通Post撤回/重发、Trash/Restore/硬删除及Community public-readable转换进入首批Post reconcile；Ticket自身审核复用Publication；所有active Ticket ReviewBlock阻止PUBLIC Update/通知。落实第4节锁序、关系角色和binding禁止规则，以及第5.2/5.3节Outbox与Post联动。 | 单/多Post、全部隐藏、Draft link、Community隐藏/恢复、Ticket ai_review_hold apply/end、hard delete的状态/缓存/通知/SQL负向及并发用例通过；失败无半完成；新Publish至少一篇可见来源；Post进度读时计算、异步重试/乱序不回写旧状态。 |
| V2-4 API 与界面        | Ticket GraphQL和前端仅用新publicationState、三版本、Draft/Public内容、TicketSource与Activity；替换旧link/unlink mutation和消费者，Workbench预览所有公开Update，Post弹窗显示内部关联；SSR分片与浏览器失效。                                                                                        | codegen/type-check/组件和浏览器定向用例通过；旧held/events/单版本及TicketPost合同无入口；公开/内部来源查询、反查和type=POST往返通过。                                                                                           |
| V2-5 验收与切换        | 填完测试/DDL/效果证据；执行第 7.2 节含派生面销毁演练、第 8 节门禁、SQL/Outbox/真实 purge；同步源文档与索引，执行完整 pnpm docs:check。                                                                                                                                                            | V2 全项、全部受控派生面 smoke 与完整 docs:check 通过才标 current；Markdown 局部检查不能代替全局门禁。保留完整快照用于恢复，不让旧应用读取新 schema。                                                                            |

### 7.1 字段、trigger 与权限迁移矩阵

矩阵记录当前 migration 的目标处置。`20261101140000_replace_ticket_posts_with_sources.exs` 在第一条破坏性 DDL 前拒绝残留 Article/Lifecycle/Trash/TicketPost/TicketFacet 数据；`20261101141000_unify_article_draft_lifecycle.exs` 保留重复的 Lifecycle 内容空库防线。其余对象、ACL 与 SQL 正负向证据按实施追踪记录；历史 migration 保留其原始定义。目标部署环境的 catalog 复核仍属于 R01 切换验收。

| 对象                                                                                                                                            | 目标处置与顺序                                                                                                                                                                                                                    | 必须验证                                                                                                                                                                        |
| ----------------------------------------------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| ArticleLifecycle/DocLifecycle state check、Ecto/GraphQL enum；TrashedArticle.restore_state                                                      | 清空旧内容后替换为 draft，移除 draft_only 接受面                                                                                                                                                                                  | Doc branch 独立；旧值 SQL 拒绝，Restore 只接新状态                                                                                                                              |
| 两类 Lifecycle 的 first_published_at、article_lifecycle_first_publication_guard / doc_lifecycle_first_publication_guard 与 published 非空 check | 新增 timestamptz；首次进入 published 由 BEFORE trigger 赋 UTC 事务时间，应用 read_after_writes；拒绝手动首次非 null 值、非空值改写/清空。guard 不因 cms_ticket_write 角色跳过                                                     | 普通/受控角色 INSERT 伪造时间、Draft 补写、UPDATE 改写/清空均失败；自动首发赋值、同值更新、撤回/重发/Restore 不改；未知/非法状态失败；记录 actual migration/catalog 和 SQL 用例 |
| TicketState.public_visibility/current_revision_id/旧单版本及其 FK/check/index                                                                   | 先改写依赖 trigger，再删旧字段/约束；State 保留 type、workflowVersion 等业务事实                                                                                                                                                  | Catalog 和运行时代码无旧字段依赖，合法 Draft/Published 路径使用 ArticleLifecycle                                                                                                |
| TicketUpdate.event_id                                                                                                                           | 先移除 `ticket_updates_ticket_event_fkey` 组合 FK 和最初 event_id 单列 FK，再删除字段、Ecto belongs_to/changeset 和 GraphQL eventId                                                                                               | migration 不依赖 DROP CASCADE；Update schema 无 TicketEvent 依赖                                                                                                                |
| TicketEvent 表、ticket_event_guard、ticket_events_append_only、相关 function/check/index                                                        | 拆完外部引用后删除；不复制历史事件。共享的 `reject_ticket_history_mutation` 若仍被 Update 使用则保留                                                                                                                              | 空库从头 migration、已有结构但内容清空后的升级均成功，无兼容表/读入口                                                                                                           |
| ticket_public_article_guard（ArticlePublic）                                                                                                    | 改为 User 类型、规范 binding/编号及同 Article 的 Revision 一致性，不再读 State 旧字段；Published 必须有 Public/首次发布事实/编号，撤回 Draft 可保留历史 Public。约束覆盖相关表的最终状态，允许 Publish 先选 Public 再转 Published | 合法 Publish 同事务成功；Worker/Case Public、不属于该 Article 的 revision 或缺少 Public 的 Published 无法提交；撤回保留旧指针合法                                               |
| ticket_public_update_guard                                                                                                                      | 改查 Published User 的 ArticleLifecycle、Community public-readable 与任何 active Ticket ReviewBlock；保留 visibility/published_at 同表 check                                                                                      | Draft、Worker/Case、ai_review_hold 及其他 active block 的 PUBLIC 插入均拒绝，INTERNAL 按权限可写                                                                                |
| reject_ordinary_ticket_row                                                                                                                      | 只解除 article_lifecycles 上的拒绝；article_stats、trashed_articles 上继续拒绝，可拆成明确的表级 guard                                                                                                                            | Ticket Lifecycle 可创建，Ticket stats/trash 直接 SQL 仍失败                                                                                                                     |
| ticket_state_article_guard、ticket_article_requires_state                                                                                       | 保留 type/Article/thread/唯一 binding/唯一 State 不变量，补唯一 ArticleLifecycle；取消 Draft User 创建即需 inner_id，曾发布 User 需编号，Worker/Case 不得编号/发布                                                                | Draft User 无号可建；Public User 有号；type 不可变；提交时缺 binding/State/Lifecycle 失败                                                                                       |
| ticket_article_identity_guard、ticket_binding_singleton_guard/delete_guard、ticket_state_delete_guard                                           | 保留身份与规范 binding 不可变；适配 State 新模型，禁止增第二份绑定/绕过删除                                                                                                                                                       | 直接 SQL 改 type/thread、删 State/binding、增加第二个 binding 均失败                                                                                                            |
| TicketPost / cms.ticket_posts、旧FK/索引/ACL、ticket_post_scope_guard及所有运行时消费者                                                         | 第7.2节清空旧关系；拆完旧guard依赖后删除旧表/模型/查询/命令/GraphQL/事件名，建立CMS.Tickets.Model.Source / cms.ticket_sources；不做兼容表/视图或双写                                                                              | 空库及清空旧内容后的升级均成功；catalog与运行时无旧关系对象/入口；清理manifest包含旧表计数，V2 seed只写新表                                                                     |
| TicketSource type check、两端FK、唯一(ticket_id,post_id)与反向(post_id,ticket_id)索引、ticket_source_scope_guard/ACL                            | 按第4.1/4.5节建立；仅type=post，两端真实且同Community，允许Draft User link公开Post；ticket_id/type/post_id不可原地替换；Post FK禁直接cascade，普通角色拒绝DELETE/键UPDATE，受控角色仍受FK/trigger约束                             | 未知/缺失type、错误thread/type、重复/跨Community/隐藏来源、原地换目标及直接cascade均失败；角色权限、同连接事务、并发审核/link/unlink/永久删除无绕过；合法多对多成立             |
| 旧article_binding_ticket_post_guard → article_binding_ticket_source_guard、BindingPersist.ensure_no_ticket_link                                 | 移除旧表依赖；查询该Post的任意持久化TicketSource(type=post)，不按待变更Community、Ticket发布态或来源可见性缩小；协同Post锁                                                                                                        | 关联/非关联Community的move/unmirror、binding DELETE/键UPDATE均拒绝；与link并发也满足硬约束                                                                                      |
| ticket_updates_append_only、ticket_update_supersedes_guard/唯一索引                                                                             | 保留不可变 Update 与同 Ticket PUBLIC supersede 链规则；不因删除 TicketEvent 而误删 Update 保护                                                                                                                                    | 原地 UPDATE/DELETE 拒绝；追加修正、去重、跨 Ticket/重复 supersede 负向通过                                                                                                      |
| TicketAssetRef 表、ticket_asset_revision_guard 及其查询/写入/删除保护消费者                                                                     | 第7.2节清空旧refs；验证共享ref新保护后删除旧表/模型/guard，不回填或并行写；所有内容资源改用 ArticleAssetRef                                                                                                                       | Draft/Revision exactly-one-owner、同Community、completeness、资产删除和Cleanup均覆盖Ticket；无TicketAssetRef运行时引用                                                          |
| ArticleAssetRef virtual thread、CommunityAsset.thread、资产GraphQL enum/filter及Assets.Query/Refs消费者                                         | 资产专属身份接纳Ticket，普通Article集合不扩张；usage谓词改draft/内部Ticket Gate；Asset归属与usage owner thread分开，迁移相关enum/check，新增受控owner-ref克隆primitive                                                            | Query/Refs的Ticket往返/筛选/分组、未知身份、跨Community/私有usage、owner/completeness/删除保护正负向；复用Post资产不重复存储/归属计数                                           |
| TicketFacet（cms.ticket_facets）数据、FK/key-value唯一索引及内部filter投影/cache                                                                | 保留新模型的Facet schema/规范化约束；切换显式清除全部旧行与旧filter投影，不能只依赖Ticket删除cascade                                                                                                                              | V2 seed前ticket_facets零行，seed后无旧Ticket ID/Facet组合；旧筛选事实不返回，新增合法Facet仍可筛选                                                                              |
| Worker/Case/tag 关系 guard、Ticket binding/numbering 约束                                                                                       | 保留业务关系隔离；TicketTag 不进入 ArticleBindingTag/Revision tag 表；无 Ticket typed 内容表                                                                                                                                      | 相同 Community/type 规则成立，Worker/Case 无 Public/编号；标签变更只递增 workflow，不写普通标签行或创建Revision                                                                 |

新增约束按事务最终不变量校验。Publish 的 Public 指针、编号与 Lifecycle 不能因逐语句检查顺序互相阻断；采用延迟约束时必须同时验证合法事务可提交、非法最终状态无法提交。应用 admission、数据库完整性和 Outbox 效果分别验收，不能只凭 trigger 成功声称效果已闭环。

### 7.2 已确认的旧内容销毁与重建

2026-11-01 用户确认：**全部旧 Ticket/Article（Post、Blog、Changelog、Doc、Ticket）及其评论、互动等关联数据均可清空重建。**不保留旧内容身份或旧发布历史，不编写 `draft_only → draft`、`held → draft`、TicketEvent → Activity 的业务数据回填。本文所述撤回/重发保留 ID、Revision 和互动，是重建后新模型内的运行规则，不承诺保留切换前数据。

| 范围                 | 切换处置                                                                                                                                                                                                                                                                                                                              |
| -------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 全部 Article 内容    | 清除 stable Article、bindings、Draft/body、Revision/snapshot、Public、typed projections、Doc branch/tree/release/历史、Trash、内容标签/pin 等关联行                                                                                                                                                                                   |
| Ticket               | 清除User/Worker/Case State、**旧TicketPost（cms.ticket_posts）**、Worker/Case/负责人/tag/asset关系、**TicketFacet（cms.ticket_facets，含version/os/module筛选值）**、Update、TicketEvent及内部Facet/filter投影与缓存；删除旧TicketPost结构后按TicketSource / cms.ticket_sources及V2 seed重建，seed前单独断言旧Facet零行及新来源表为空 |
| 评论与互动           | 清除目标 Article 的评论/回复、reaction/upvote/emotion、collect 关系、read/view state、view/interaction stats 等派生事实；保留账号与用户创建的收藏夹等独立容器，清除内容条目                                                                                                                                                           |
| 审核、历史与异步任务 | 清除/作废目标 Article、评论、Ticket 的 Review request/result/block、AlertWall 引用、Activity、Outbox 与排队任务；旧 Receipt 去除业务 payload 并保留最小 command identity 终结记录，使旧 commandId 重试返回目标已清除，不重新创建内容；仅与旧内容无关的其他领域记录保留，跨领域派生数据仍须按下表处置                                  |
| 资产                 | 清除内容 asset refs/usage；共享资产目录、Community logo/封面与仍被其他对象使用的文件保留。仅按既有 Assets 合同回收已确认无引用的对象，不以清内容为由批量删 provider 文件                                                                                                                                                              |
| 账号与 Community     | 保留用户、Community 身份/Lifecycle、成员/计费与非内容配置；按新空内容重算相关内容计数/搜索索引。保留 Community 编号 counter 的高水位，防止旧 URL 被新内容复用；旧路径失效，不重定向到新 Article                                                                                                                                       |

用户可见派生面必须独立登记，不能假设删除 Article/Outbox 会清除跨领域快照：

| 派生面 / 初始盘点入口                                                                                         | 必须选择的清除、失效或保留方式                                                                                                                   | 恢复流量前的证据                                                                                                                                          |
| ------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------ | --------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Messaging notifications、notification deliveries、Inbox badge；`messaging/notifications/`、`messaging/inbox/` | 删除目标旧Article/评论/Ticket的站内通知快照、聚合成员和delivery/retry；混合聚合记录须移除旧目标快照或整条失效，重算未读数；独立账号/系统通知保留 | 通知列表/详情/摘要/未读badge不再展示旧标题、摘要、正文、作者快照，delivery重试不再投递旧内容；无关通知仍可用                                              |
| ArtimentMentions 与 Messaging mentions；`cms/artiment_mentions/`、`messaging/mentions/`                       | 清除旧目标/来源的mention事实、摘录、收件箱投影、去重/投递任务和缓存；不只删外键行                                                                | 查询双方目标、摘录和未读数均无旧内容；延迟mention任务不会复活记录                                                                                         |
| Press、公开feed/RSS与订阅输出；`cms/press/`、`backend/press/`、RSS route/config                               | 独立服务存储、缓存和生成的HTML/JSON/XML逐项清除/失效；保留站点/订阅配置并以新空内容重建，不保留旧条目snapshot                                    | 各实际启用域名/feed/RSS旧URL返回404/410或无旧条目的新输出，搜索/列表无旧标题摘要；不得只验证Phoenix返回空                                                 |
| sitemap 与索引入口；Community sitemap、实际静态构建/SEO输出                                                   | 重建含Article URL的sitemap及缓存、删除旧内容条目；纯产品页面条目保留；通知搜索索引执行内容清空                                                   | 实际sitemap/index无旧Article URL，旧locator不复用；静态生成物与在线端一致                                                                                 |
| Widget/嵌入式内容；`frontend/widget/`、其API/loader与受控缓存                                                 | 失效受控widget响应、已缓存列表/预览、持久化内容query数据；初始化/重新连接时重新取新空列表；保留配置与安装关系                                    | 刷新/重连后的实际嵌入无旧标题摘要，旧详情链接404/410；离线第三方快照无法远程抹除，记录范围限制，不作为已清除数据计数                                      |
| email/push 与其他外发通道；Messaging delivery、实际队列和供应商调度                                           | 停止/撤销未发送、计划发送和retry任务，清除受控模板payload与历史UI中的旧内容快照；仅保留必要不含内容的投递元数据                                  | 实际启用通道的pending/retry为零或明确作废，不发旧标题摘要；已发送到邮箱/设备/第三方RSS客户端的副本无法保证撤回，明确记录该限制，仅保证我方旧URL不展示内容 |

R01 manifest 对每个派生面记录实际表/服务/存储/cache key、target/source ID及快照字段选择条件、清除/保留动作、数量、执行顺序、所有者和验证入口；没有启用的通道须附配置/生产者盘点证据，不能默认省略。保留记录只可展示“目标内容已清理”等无旧内容的占位并令链接404-safe，不能仅让URL变404却仍展示旧标题/摘要；不承诺抹除已脱离我方控制的外部副本。

V2-0 生成实际表/FK、派生面、外部索引、队列和资产usage manifest，TicketFacet必须单列实际表、清理顺序/选择条件、旧Ticket ID集合、清理前后数量及内部筛选查询；不能用 `TRUNCATE ... CASCADE` 推断范围。开发/测试可重建可丢弃数据库；有保留账号/Community的环境只执行上述内容及派生面清理。清除无关独立业务数据须另行明确。

切换操作顺序固定为：

1. 在隔离副本演练 manifest、清理顺序、migration 和 V2 seed；记录前后对象数量及编号高水位。建立并验证包含旧 schema、数据与必要服务配置的完整环境快照。
2. 暂停旧应用公开读取、内容写入、importer、审核应用、Messaging/mention/Press/feed/RSS生产及email/push等外发consumer；排空或作废旧任务和供应商未发调度，禁止旧版本在新 schema 上重连。
3. 按 manifest 先拆除阻止维护清理的特定旧 append-only/identity guard 及外部 FK，再按依赖顺序清除旧内容；记录具体 DDL 和恢复/替换对象，不对全库禁用 trigger。清理仅由维护入口在维护窗口执行，不开放产品运行时删除旁路。保留项和资产共享引用逐项核对。
4. 应用新增 migration 到目标结构，执行第 7.1 节 catalog 核对、角色 grants 与空内容断言，再运行 V2 seed。新 Draft 的 first_published_at 为 nil；首次新 Publish 由数据库guard原子赋 UTC 时间，不借旧快照补历史。
5. 按派生面manifest逐项清理Messaging/mentions、独立Press/feed/RSS与搜索投影，重建sitemap、失效widget/旧URL/CDN/浏览器持久化内容缓存，重算未读数及其他保留计数；验证新内容不复用旧编号。新应用创建/首次编辑/发布/审核/Community恢复/永久删除及各启用派生面的smoke均通过，确认旧外发任务不会恢复后，才恢复请求与新worker。
6. 切换失败时保持流量关闭，选择前向修复，或恢复完整旧环境快照并处理外部索引/缓存一致性；不让旧应用读取新 schema，不把部分表恢复当作回滚。

用户已授权旧内容按本节清空重建。本轮只对 `localhost:5432/groupher_server_test` 执行 `MIX_ENV=test mix ecto.reset`，以 drop/create 后从空库运行全量 migrations；没有触碰生产/共享数据库或外部服务。`20261101140000_replace_ticket_posts_with_sources.exs` 在首次 drop 旧关系表前有空库 preflight，`migration_preflight_test.exs` 验证残留 Article 会被拒绝；`20261101141000_unify_article_draft_lifecycle.exs` 也检查核心 Article/Lifecycle/Trash 表。此演练验证空库重建路径，不代表已验证选择性派生数据清理、快照恢复或外部渠道清理；这些操作不在本轮范围内。若未来保留旧内容，须另立数据保留迁移合同，不能直接套用本节。

## 8. 验收矩阵

每项对应 [实施追踪](roadmap/inventory.md#v2-实施追踪)的规则 ID；填写实际测试文件/用例名、migration/catalog 输出、执行命令和结果。计划中的文件不算证据，T0–T5 的旧通过数量不算 V2 验收。

1. **Article 基础与切换（R01/R12）**：第7.2节全部数据/派生面、完整快照恢复及编号不复用完成演练；TicketFacet清理前后计数、seed前零行、无旧Ticket/Facet筛选结果有独立断言。通知/feed/widget无旧内容，外部副本限制如实记录；两类首次时间DBguard的SQL正负向及新状态/Activity/计数/search/feed/cache幂等通过。
2. **内容、版本与 API（R02/R03/R04/R08）**：无TicketDraft/Revision；真实Ticket内容全流程不写普通typed/tag/cover行。Assets.Query/Refs按第3.6节验证Ticket thread enum/filter/归属统计/usage DTO、draft生命周期与强类型内部Gate；复制/owner/completeness/删除保护正负向覆盖User/Worker/Case、未知身份、跨Community/私有使用及删除来源Post；存储量不重复，TicketAssetRef退役。首次编辑/三版本/Receipt、GraphQL权限/nullable、仅工作变更不生Revision及内部搜索/编号均通过。
3. **来源与 Community（R04/R05/R06/R08）**：TicketSource完整替换旧模型/表/命令/GraphQL/事件名，type只接受POST；多对多、去重、重复命令无重复效果、重新关联新ID、两端FK/type/Community/不可原地换目标均有用例。公开/内部来源列表、Post反查及1/2/101条批量/分页可用；零Post来源、唯一隐藏Post、多Post全隐藏的新Publish均拒绝，已Published多Post全隐藏继续Published。ReviewBlock、Post撤回/重发、Trash/Restore、永久删除、link/unlink及Community非公开/恢复均符合第4节；单Post来源Community隐藏转Draft、恢复不重发，active/read_only互转不降级。先后顺序相反结果一致；多Community/多Ticket批量、并发锁序、失败回滚与Outbox原子性通过。
4. **审核与数据库（R07/R08/R09）**：ai_review_hold 仍 Published 时 public Gate、PUBLIC Update 和通知全部拒绝；其 apply/end 也写缓存效果，解除非 ai_review_hold 不自动发布。当前本地证据包括 `backend/api/test/groupher_server/cms/tickets/commands/mutate_test.exs`（active ReviewBlock、队列通知抑制、TicketSource type/identity/scope/删除 SQL guard、参与者受众），`backend/api/test/groupher_server/cms/articles/revision_target_test.exs`（Ticket Draft 与首次发布时间 SQL guard）和 `backend/api/test/groupher_server/cms/articles/bindings_test.exs`（Draft/隐藏来源、关联及非关联 Community 的 binding SQL guard）。第 7.1 节其余数据库对象、角色和同连接事务条件未在本地/测试库范围验证部署环境 catalog/ACL。
5. **效果与前端（R10/R11）**：第5.2节每行同时验证浏览器key、Ticket/Post tags和durable Outbox，包含Ticket自身ReviewBlock、Community与Post永久删除；第5.3节Post进度覆盖无关联/全TODO/全DONE/只有WIP/混合，异步失败重试和乱序不产生旧状态，unlink/删除捕获旧目标。通知投递时当前关联/资格、隐藏抑制和去重有测试。内部Activity的source_linked/source_unlinked与不可变supersede合同完整。前端定向用例位于 `frontend/core/unit/DsbThread/Kanban/tests/TicketWorkbench.test.tsx`、`frontend/core/unit/DsbThread/CMS/Posts/TicketActionsModal.test.tsx`、`frontend/core/hooks/useKanbanTickets/index.test.tsx`、`frontend/core/unit/DsbThread/Kanban/tests/TicketTimeline.test.tsx` 和 `frontend/community/src/routes/$community/ticket/-$id.test.tsx`；覆盖初次编辑、三版本、active block PUBLIC 禁用、重发预览、内部关联提示、缓存失效、Timeline 与 205 个来源按 100/100/5 分片。真实 CDN purge 和公开 URL smoke 属于 R12 指定环境验收。
6. **上线证据（R12）**：公开Scope可组合SQL、无逐行权限查询；查询计划、批量锁时间和purge量有证据。codegen/type-check/必要测试、各派生面真实URL/CDN smoke及**完整 pnpm docs:check**均通过才更新current。Markdown链接/表格/diff只是局部证据；代码JSDoc或任一后续门禁失败都必须记录失败和未运行项目，不以“与V2无关”标绿。V2-0原型和当前文档门禁通过不替代最终实现验收。

## 9. 文档责任与后续产品决策

本文只拥有 Ticket V2 的领域增量；[Gate 当前入口](../gate/README.md)、[Community Lifecycle](../lifecycle/contract.md)、[Article Revision/Draft](../article/roadmap/revision-draft-target.md)、[Article Community](../article/article-community.md)、[Assets V5](../../assets-hub/roadmap/revision-usage.md)及 [Command/Gate/Lifecycle 写入边界](../../migrations/cms-command-gate-lifecycle-persist-boundary.md)分别拥有其通用合同。相关文档已同步本地实现的 Ticket 条款；生产数据重建和外部 purge 证据仍只在 R01/R12 标记为待完成，不把本地通过扩展成生产验收。

| 实施出口 | 应同步的文档与证据                                                                                                                                                                                                     |
| -------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| V2-0     | 合同矩阵、TicketFacet/派生面清理范围、数据库 preflight 与资产入口盘点已写入本文和 inventory；Tickets README 指向当前 V2；T0/implementation 保留第一版事实并链接被取代的规则                                            |
| V2-1/2   | Article Revision/Draft 的 draft、first_published_at、首次编辑及 Ticket 内容/资产 primitive 已实现；TicketPost 退役为 TicketSource/type；GraphQL enum/nullability、Activity/trigger 和 Assets.Query/Refs 证据见 R02–R08 |
| V2-3     | Community Lifecycle 事务编排、任意 TicketSource binding 保护、Post 进度读时聚合与 Outbox 联动已实现；相关 Article Community、Lifecycle、Post/cache 文档已同步                                                          |
| V2-4     | Post current-contract、Dash query workflow、Workbench/ActionsModal、SSR 分片、共享 cache golden vectors 与浏览器失效已实现并通过本地测试/type-check                                                                    |
| V2-5     | 本地全量测试、codegen、type-check、完整 docs:check 与测试库重建演练通过；部署环境历史数据重建、独立派生面清理、快照恢复与真实 CDN/URL smoke 不在本轮范围，T0 结论继续作为第一版历史记录                                |

以下产品选择继续独立评审，不改变第 3～5 节已冻结的可见性与 Publish 条件：

- 普通 Post/Blog/Changelog/Doc 是否向作者开放“撤回为 Draft”按钮、撤回原因与重新发布审核流程。基础转换先提供，但未明确开放的入口由 Gate 拒绝。
- 普通 Article 重发后历史评论/互动是否原样重新展示。技术默认保留并恢复；产品如需隐藏历史互动，应另定义展示投影，不能删除事实。
- 已 Published 的多 Post Ticket 后来所有来源隐藏，仍可保持 Published 并展示独立内容；Draft Ticket 不得在所有来源隐藏时新 Publish。若未来要改变任一规则，应同步修改第 4 节和对应验收，不能把“保持公开”解释为“允许新发布”。
- TicketSource首批只支持Post；Comment/SurveyResponse/Conversation、客户通话与外部任务集成只保留第4.6节扩展方向。来源权限、发布资格、降级规则、同步方向/冲突与渠道模板等随接入单独确定，不在当前V2提前实现或替换Post规则；交互协议沿用统一接入层。
- **TODO：Worker Ticket 的 Agent 工作上下文。** 支持用户在自己现有的 Codex 工作流中，通过 Groupher 提供的 MCP 工具读取 Worker Ticket，并按时间追加内部记录：关键发现、判断依据与决策、阻塞、验证结果及交接摘要。配套 Codex Skill/提示词约定在这些关键节点写回，并要求记录证据与待验证项；MCP 接口负责身份、权限和字段校验。下次接手先读取这些记录作为上下文。此能力不采集 Codex 内部逐字推理或完整执行日志，也不要求 Groupher 托管 Codex Run；记录只对具备 Worker 内部读取权限的成员可见，具体记录模型、写入命令和鉴权合同在实施前确定。
