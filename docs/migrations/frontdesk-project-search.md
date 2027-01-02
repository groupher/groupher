# FrontDesk Project 与 Search 实施清单

> 状态：planned

原设计基于 dev 的 5ef60b9a1。实施前按[总计划](interaction-search-eventhub.md)重核版本与共享入口。本文登记任务与本地验收结果，已实施范围见各批记录。[FrontDesk Project](../feature/front-desk/roadmap/project.md) 与 [QueryBuilder](query-builder.md) 各自独立交付，可并行推进[顶层 Search](../feature/search/roadmap/search-context.md)。现状见 [FrontDesk](../feature/front-desk/README.md)和 [Search](../feature/search/README.md)。不增加旧接口适配、历史数据迁移或双写。

## 执行顺序

```text
F0 → F1.1 → F1.2 → F1.3 ┬─ 加 MG0 → F2 = MG1 ┐
                        └─ F3 Press / F4 ────┴→ F5
Q0 -> Q1 -> Q2 -> Q3 / Q4 -> Q5

S0.1 -> S0.2 (+ Q1) -> S0.3 -> S0.4 -> S3.1..4 (+ Q2)
  |                               |
  +-> S0.5 -> S1 PG --------------+--> S2.1 -> S2.2 (+ F1.3) -> S2.3 -> S2.4

S2.4 + S3.4 → S4.1 ┬→ M1 匹配验证
                   └→ S4.2 (+ S3.1～3、排名决策、B4) → S4.3 → S5 → UI0
```

F2、S2.3、S4.2 和 M1 的真实接入 还须满足[跨计划依赖表](interaction-search-eventhub.md#跨计划依赖表)。F2 与 F4 都涉及发布文件，按函数分批合并并在 F5 验证组合行为。S1 的纯 PG 基础查询是 S2 前置，扩展选型实验不阻塞 S2。每项通过后记录提交、夹具、命令、结果及未决项，再勾选。未通过时保留失败样例，先修本批，不把未验收接口提供给下一批。

## F · 资源提取（与 Q 独立）

Scenarios 见[F0～5 与 MG1 同批验收](business-scenarios.md#内容关系与直接提醒)。

以下源码位于 [CMS](../../backend/api/lib/groupher_server/cms/)，测试命令在 backend/api 执行。每批新增测试放入对应现有用例或文末指定的新目录。

### F0 · 固定行为基线（无前置）

- [ ] 从 [Article 读取](../../backend/api/lib/groupher_server/cms/front_desk/article.ex)、[评论读取](../../backend/api/lib/groupher_server/cms/front_desk/comment.ex)取得真实详情、identity、Lite、评论 json/version 和仅 html 的返回。补同一文章双社区绑定、已撤权、空正文、未加载关联和草稿与公开版不同的夹具。
- [ ] 用同一份含重复 @、内外链接、评论锚点、图片及代码块的 Plate 文档记录候选顺序与位置、Edge、通知意图、审核资产、Press 输出、索引字段。记录输入版本、SQL 数和耗时。运行下文 F0–F4 现有测试并区分基线失败。
- [ ] 输出来源 × 字段 × 可用性矩阵和消费者清单。标明每个调用点所属事务、授权入口、空值语义。未能识别局部选列时先补读取合同，禁止猜测默认值。

### F1 · 通用入口（依赖 F0，F1.3 提供提取能力）

- [ ] F1.1 将[返回样例](../feature/front-desk/roadmap/project.md#f11-返回样例与版本边界)转成断言，区分各类版本和原始 JSON 证据。按[字段矩阵](../feature/front-desk/roadmap/project.md#f1-实施矩阵)将 F0 样例转为参数化测试，逐格固定输出形状、错误和选列来源，尤其是仅 HTML 的默认 version 不得读出。
- [ ] F1.2 依赖 F1.1。明确各发布入口谁选择版本、谁加载正文、谁持有已解析结果。Article 使用选定 Snapshot，Comment 保留 version/hash。F2、F4 共用同一输入，不允许各自重新查询当前版。增加根 FrontDesk、CMS 根 Facade、CMS.FrontDesk 的 project/2 委托与字段白名单。实现文章、评论、已加载正文、BodyBag、文档 Map 与 AST 分发。按[输入与错误合同](../feature/front-desk/roadmap/project.md)建立测试。
- [ ] F1.3 依赖 F1.2。从 [Parser](../../backend/api/lib/groupher_server/cms/artiment_mentions/parser.ex)和 [Assets.Refs](../../backend/api/lib/groupher_server/cms/assets/refs.ex)识别纯解析部分，复用唯一实现。先提供有序提及候选及正文资产候选，保留用途和原始位置。解析层禁止调用 Capture 或资源库。新建 test/groupher_server/cms/front_desk_project_test.exs。断言字段精确、非法字段整单失败、合法空值、缺绑定、损坏 JSON、越界 AST、重复引用。Telemetry 覆盖关联任务，投影本身零 SQL；普通字段零 AST 解码，多个结构字段对同一 JSON 解码一次。通过 F1 命令后开放给消费者，Search S2.2 不必等待 F2～F5。

### F0～F1.3 本地验收记录

MEH-03 首批实现为 `7f654f4e3`，基线为 `d311019a4`。独立 secondary 测试库完成现有迁移，本批无新增迁移。使用[原生回归](../../backend/api/test/groupher_server/cms/front_desk_project_test.exs)的 F0 样本。在两次独立 VM 内运行相同夹具，历史 VM 从 git show 加载 7 个改动模块，逐个核对编译来源和已加载模块指纹，确认旧版没有 project/2 和评论选列标记。其余业务源码与基线一致。历史 VM 只在内存编译，候选 VM 单独启动。

历史 VM 加载下文 F0～F4 的既有用例，157 项通过，0 失败。候选版合并运行上述用例与新增测试，164 项通过，0 失败。单独执行 `MIX_ENV=test mix test test/groupher_server/cms/front_desk_project_test.exs`，7 项通过，含真实详情、identity、Lite、双绑定、撤权及版本 2 的局部评论选列。后端风格检查显式指定 `RAW_SQL_BASE=d311019a4 MIX_ENV=test mix lint.style`。

#### 真实发布与读回

输入为 756 字节 Plate JSON，两个版本均经 `CMS.Articles.create_and_publish_article/5` 创建并首次发布 Post，再按社区路径读取。基线 Snapshot 为 `b194342b-50bb-4c62-942f-50b7e42e7219`，文章 version 为 495997374。候选 Snapshot 为 `e84cea19-66de-4b94-b877-8555d06bad73`，version 为 1241892943。各次独立生成身份，逐次核对原始 JSON 与输入完全相同，Press 和索引沿用该次 Snapshot。

块 p1 的 [0,0] 到 [0,7] 依次为 Bob、xx/post/12、Bob、yy/post/36、Doc、评论锚点、Ticket、外链。共 8 个候选，落库 6 条边，Bob 边计数 2，单条 mention.notify 意图仅含 Bob。两处图片分别保留位置 1 和 3。审核直接用同份原始 JSON 调用 comment_images，命中纯文本、图片和代码块三项。文章审核使用 Snapshot 资产关系。Press 核对 HTML 和 Markdown，索引核对标题、纯文本、摘要和 Snapshot。

| 入口             | SQL 次数（两版） | 耗时 µs（基线 / 候选） | 调用进程内存 B（基线前后 / 候选前后） |
| ---------------- | ---------------: | ---------------------: | ------------------------------------- |
| 创建并发布       |              156 |        167517 / 115631 | 197072 → 178752 / 197072 → 279216     |
| 详情读取         |               13 |          26090 / 98374 | 163584 → 427976 / 264048 → 428032     |
| 评论审核媒体扫描 |                1 |            8439 / 8346 | 426600 → 197352 / 426600 → 197352     |
| Press 文章投影   |                0 |            8074 / 6066 | 197128 → 88768 / 197128 → 88768       |
| 现有搜索投影     |                1 |          14950 / 13385 | 88768 → 55504 / 88768 → 55504         |

使用 Repo 查询事件按调用进程计数，夹具准备、绑定编号查询及结果核对在计时外。发布最慢为 comments 查询，基线 33.2 ms，候选 32.2 ms。详情最慢为 articles 查询，分别 2.1 和 6.3 ms。两次均为单样本，包含跟踪开销。进程内存为 `Process.info/2` 前后读数，受垃圾回收影响，未测峰值。SQL 次数一致，写入列顺序及同秒更新时间字段存在差异。

用 VM 调用计数和调用进程的 Jason.decode/2 参数匹配原始 JSON，两版发布均解码 5 次。BodyBag 校验和 WorkingCopy 资产各 1 次，Publishable 校验 2 次，PlateJSON 1 次。Publication、资产同步、Parser、Capture 各执行一次，Capture.execute/3 委托 /4。发布内含一次 FrontDesk 读取。另行读取、审核、Press 和索引均未解码该正文。F1 独立样本为 650 字节，普通字段零解码，五项结构字段一次解码，已解码 AST 零解码，三种调用均零 SQL。原生回归单次结构投影 85 µs，返回值平铺大小 10536 B。

#### 来源与字段

| 来源                                     | 可用字段与条件                                                                                                      |
| ---------------------------------------- | ------------------------------------------------------------------------------------------------------------------- |
| Article identity                         | identity，绑定齐全时 locator、community、locale。缺作者或正文时拒绝请求对应字段                                     |
| Article Lite                             | identity 字段加标题、摘要、Snapshot、文章 version、发布时间、更新时间、已加载作者和两组标签                         |
| Article 详情                             | Lite 加完整文档格式、缩略图与结构候选。Doc 详情允许 subtitle 为空。body_hash 仅在明确提供时可用                     |
| Comment                                  | identity、已加载作者、匹配父文章绑定时 locator。正文能力取决于 body 的选列证据                                      |
| 完整 CommentBody                         | HTML、Markdown、纯文本、toc、摘要、hash、评论 version 和结构候选。裸结构缺少选列证据时拒绝默认 version 和 toc       |
| 局部 CommentBody                         | 编辑读取明确标记 json/version，允许 version 和结构字段。提及读取标记 html，只允许 HTML。包装为 Comment 仍受相同限制 |
| ArticleBody、ArticlePublicBody、文档 Map | HTML、Markdown、纯文本、toc、缩略图及结构候选。文档 Map 明确附加 digest 时可用                                      |
| BodyBag                                  | 文档字段加已有摘要和 hash，允许空字符串与空 toc                                                                     |
| Plate AST                                | written_references、mentions、references、links、asset_refs。空列表返回空候选，损坏输入或超限整单失败               |

#### 消费入口与事务归属

- [Article 发布](../../backend/api/lib/groupher_server/cms/articles/publication.ex)在命令事务内锁定文章、绑定和公开头，选定 Snapshot 后交给 Capture 与审核。WorkingCopy 资产同步由写入事务持有，发布复制引用至 Snapshot。
- [Comment 创建与修改](../../backend/api/lib/groupher_server/cms/comments/mentions.ex)由评论命令完成 Gate 校验和写入。创建使用已插入正文，修改在事务内读回正文，保留 version、hash 和更新时间。[审核请求](../../backend/api/lib/groupher_server/cms/review/request_submission.ex)冻结原始 JSON 的媒体证据。
- [Doc 发布](../../backend/api/lib/groupher_server/cms/doc_tree/publish/queue_release.ex)由队列发布事务选择冻结或审批通过的 Snapshot。[Ticket](../../backend/api/lib/groupher_server/cms/tickets/persist.ex)从公开头读取 Snapshot 并保留发布时间。[Seed](../../backend/api/lib/groupher_server/cms/production_seed/privileges.ex)由导入流程持有正文并确认目标。
- [Press](../../backend/api/lib/groupher_server/cms/press/query.ex)先经公开读取再组装输出。[索引投影](../../backend/api/lib/groupher_server/cms/search_artiments/projection/article.ex)消费已授权详情，另查统计。投影本身不持有事务或重新选版。

F2 由 05 接入 MG1 并验证事务回滚，F3 迁移 Press，F4 对照审核与资产差集，F5 复跑组合路径。上述入口仍按原有调用链运行。当前未覆盖草稿与公开版差异的同源发布对照、完整拒绝路径 SQL、并发发布和生产验收。

### F2 · Mentions 当前关系（与 MG1 同批）

F1.3、MG0 通过后由 CMS.Mentions 主责，按 [MG1](mentions.md) 共用一份入口清单、一组测试和一次验收。FrontDesk 提供有序候选，正文所属领域选择版本并持有事务。

- [ ] 修改 [Article](../../backend/api/lib/groupher_server/cms/articles/publication.ex)、[Comment](../../backend/api/lib/groupher_server/cms/comments/mentions.ex)、[Doc](../../backend/api/lib/groupher_server/cms/doc_tree/publish/queue_release.ex)、[Ticket](../../backend/api/lib/groupher_server/cms/tickets/persist.ex)和 [Seed](../../backend/api/lib/groupher_server/cms/production_seed/privileges.ex)。传已选正文，保留各自 revision、community、时间和 operation_ref。评论保留 version/hash，Ticket 保留发布时间。
- [ ] [Capture](../../backend/api/lib/groupher_server/cms/artiment_mentions/capture.ex)在事务内统一取 written_references。按[MG0 / MG1](mentions.md)传递有序位置与必要范围。目标确认、连续提及、关系更新和通知意图由 CMS.Mentions 负责。Seed 也走同一纯提取，移除入口重复解码。投递不重读正文。
- [ ] 对照 F0 验证四类发布、评论创建与修改、删引用、过期版本、无提及快速路径、解析失败回滚及 Ticket、Seed。用事务替身核对位置、关系和重复登记不多出提醒意图。真实交接、撤销乱序和重放留给 MG3，不将替身结果作为正式启用依据。

### F3 · Press（依赖 F1）

- [x] [Press](../../backend/api/lib/groupher_server/cms/press/projection.ex)改取公共内容和社区标签，保留 URL、发布时间、feed、manifest 语义。验证双绑定、空摘要、更新后版本和正文一致。只取已生成格式不得解码 AST。

#### F3 · Press 入口与验收

[Press.Query](../../backend/api/lib/groupher_server/cms/press/query.ex) 继续负责公开社区、配置、线程、Gate 与批量详情。文章、Feed、manifest 使用同一份授权结果。列表分批和限量沿用原合同，Feed 与 manifest 共享排序和条目构造。任一条目缺失必需字段时返回整批错误。

[Press.Projection](../../backend/api/lib/groupher_server/cms/press/projection.ex) 从 FrontDesk.project/2 取身份、绑定路径、标题、摘要、HTML、发布时间、更新时间、作者和社区标签。文章额外取 Markdown。Press 用同一详情上的 Snapshot ID 作为 content_version，按公开更新时间排序。作者名称、头像和标签 slug 来自已加载的展示字段，标签按投影 ID 对应，区分 community_tags 和 article_tags。Doc 保留公开 slug。普通字段不调用 PlateJSON，也不重新取当前版。

[回归](../../backend/api/test/groupher_server/cms/press/projection_test.exs) 使用两个社区不同的绑定编号与标签，按绑定读取同一篇文章。比较公开版本、空摘要、HTML、Markdown、作者、canonical URL 和 manifest。保存草稿后保持原版，发布后文章、Feed、manifest 的版本和正文一致，Feed 与站点 revision 随版本变化。输入为损坏 JSON 时仍可读已生成格式。只提供 HTML 时 Feed 可读，文章缺 Markdown 返回错误。缺 HTML 时整批失败。

在独立测试库关闭 Press 内部 URL，未执行外部请求。联合 Press 与 FrontDesk.Project 回归 27 项通过，12.4 秒，seed 621213，max_cases 1。直接投影用例同时监听 Repo 与 Project 解码事件，零 SQL、零解码。单次文章投影 11 微秒，结果平铺大小 1688 字节。F0 的 756 字节同源样本中，Press 投影 16 微秒、零 SQL，完整详情读取 13 条 SQL。单样本耗时只作记录。

在 #694 合并基线 c5d118da7 上补齐两项迁移，原生复跑上述三份测试，27 项通过，10.1 秒。F0 同源样本发布 156 次查询，详情读取 13 次，Press 投影零查询、12 微秒。

### F4 · 审核与资产（依赖 F1）

- [x] 对照 [Review.Media](../../backend/api/lib/groupher_server/cms/review/media.ex) 的路径正则与 Assets.Refs 的节点遍历。用正文图片、重复路径、纯文本路径、非图片、跨社区、失效和版本不符的资产列出差集。先解释每项差异并补测试，禁止漏审或把解析失败当空集。
- [x] 迁移 comments/commands/{create,update}、review/{request_submission,commands/recheck}、articles/{publication,binding_review}、doc_tree/publish/queue_release 和 assets/refs 的重复提取。纯 SQL 精简选列保留。文章审核继续使用已提交 Snapshot 引用。封面、暗色封面、显式引用、资产验证与签名留在领域。
- [x] 断言审核输入覆盖、用途、去重、版本与资源使用历史，正文失败时不得提交错误引用。运行 F4 命令并比较发布和重审 SQL。

#### F4 · 依赖核对

[取证差集、SQL 与回归](evidence/frontdesk-review-assets.md)记录 #694 合并基线上的原生结果。F2 与 F4 共享已选 Snapshot，分别在发布链中处理提及与审核。评论创建、编辑及重放依赖 #694 的完整正文标记，局部选列由 06 维护。

- [评论创建](../../backend/api/lib/groupher_server/cms/comments/commands/create.ex)和[更新](../../backend/api/lib/groupher_server/cms/comments/commands/update.ex)从原始正文 JSON 取审核图片。[RequestSubmission](../../backend/api/lib/groupher_server/cms/review/request_submission.ex)冻结首发 version、body_hash 和图片，后续按同一版本与哈希取 plain_text，保留此处的精简 SQL。[重审](../../backend/api/lib/groupher_server/cms/review/commands/recheck.ex)按当前策略范围核对可用社区。
- [Review.Media](../../backend/api/lib/groupher_server/cms/review/media.ex)从序列化正文扫描 original 路径，去重并筛选社区内 active 图片。纯文本和代码中的路径可能命中。[BodyRefs](../../backend/api/lib/groupher_server/cms/assets/body_refs.ex)按节点保留重复位置，另含附件、嵌入和显式引用。[Assets.Refs](../../backend/api/lib/groupher_server/cms/assets/refs.ex)在 WorkingCopy 事务内验证资源归属、状态，合并封面及附件，再复制使用关系到 Snapshot。两条证据分别核对，不能用结构候选替代审核路径。
- [文章发布](../../backend/api/lib/groupher_server/cms/articles/publication.ex)和[绑定审核](../../backend/api/lib/groupher_server/cms/articles/binding_review.ex)按 Snapshot 引用、用途及图片类型取证。[Doc 发布](../../backend/api/lib/groupher_server/cms/doc_tree/publish/queue_release.ex)和重审额外过滤 active。签名核验状态、版本、类型及大小，失效或错版导致整批失败。评论先验证完整正文，非法结构返回错误。资源归属错误回滚写入，保留原关系。

### F5 · 收口与阶段交付（依赖 F2、F3、F4）

- [ ] 复核 [Snapshot](../../backend/api/lib/groupher_server/cms/snapshot/query.ex) 的摘要获取，截断和删除占位留给调用方。禁止为单字段增加预加载。Diff、Publishable、BodyBag 校验、Publisher、容量 SQL、Messaging 投递不强制迁移。
- [ ] 在仓库根运行下列清单，逐项标注已收口或保留原因。新增调用方按同一标准分类，不以命中数归零为验收目标。

```bash
rg -n 'PlateJSON.decode|Parser.mentions|comment_images|collect_body_asset_refs|\.body\.(plain_text|digest|json|html|markdown)' backend/api/lib
```

- [ ] 运行组合回归，核对发布、编辑、删除与权限变化，记录 SQL 对照；将已实现用法回填 FrontDesk README。F5 只确认提取与组合行为，正式提醒按 MG3 放行。

#### F5 独立联验

原验收基线 67e732bea 含 #700 合并头、#701 和 #702。发布、评论、Doc 与 Ticket 的捕获切到 MG1，统一登记和清理。同一发布只写 MG1，未启用 MG2 及正式提醒。当前 dev 已包含 #700、#701 和 #702；正式切换须与 05 的入口清理和通知切换协调。旧 Doc/Post 联测仍断言 `mention.notify`，不属于本次 F5 通过的聚焦范围。

原 F0 的 756 字节输入包含不存在的路径与 Ticket，MG1 返回 unconfirmed_mention_target。拒绝后资源关系数量不变，目标用户无新边。换用真实 Post、跨社区 Post、Doc、评论和 Ticket 后，同一份 846 字节正文产生七条关系，八个位置，重复用户保留两个位置。文章审核保留两条图片使用记录，评论原始路径包含正文和代码，去重后三张图片。公开快照 ID、Press 和索引一致，评论写入的版本、哈希与冻结审核及关系一致。

| 入口         | SQL 次数 | Project 解码 | 耗时，微秒 |
| ------------ | -------: | -----------: | ---------: |
| 原夹具拒绝   |      103 |            2 |      58038 |
| 真实目标发布 |      157 |            2 |     148718 |
| 详情         |       13 |            0 |       7518 |
| 原始审核路径 |        1 |            0 |        447 |
| Press        |        0 |            0 |         16 |
| 索引         |        1 |            0 |       3999 |
| 同源评论     |       57 |            1 |      82088 |

F0 发布为 156 条 SQL，同一原始夹具在 MG1 下拒绝，成功夹具改变了目标与正文长度，不能据此归因性能变化。文章的两次解码分别来自 WorkingCopy 资产候选与 Snapshot 引用，分属不同选版阶段。评论创建、回复、编辑的 SQL 分别保持 43、110、80，解码由各两次降至一次。首次创建后冻结审核，回复和编辑同步注册，最终关系写入仍复核选版。错误父绑定在解码前拒绝。各耗时为独立样本。

Snapshot 只在已有正文预加载后取 digest，截断与删除占位由摘要调用方负责。入口清单中 Project 负责解析，Review.Media 扫描原始路径，生产种子保留权限检查，GraphQL 直接读取已加载 Ticket 和内容格式。旧 Capture 与 Tickets.Mentions 留待切换清理，后者没有现役调用。旧图 Revision、历史事件、种子清理与通知属于联合切换。

隔离测试库，seed 0，max_cases 1，123 项通过，35.2 秒。覆盖实际创建、更新、重放、删除、事务回滚、权限裁剪、绑定失效、Press、审核及资源。首次运行暴露错误父绑定先解码的问题，修正后复验通过。

```bash
MIX_ENV=test mix test test/groupher_server/cms/{mentions_real,front_desk_project,mentions_comment_write,mentions_mg1_projection,mentions_mg1,mentions_comment_scope,review_regression,artiment_review}_test.exs test/groupher_server/cms/assets/front_desk_review_evidence_test.exs test/groupher_server/cms/press/projection_test.exs test/groupher_server/cms/comments/review_blocks_test.exs test/groupher_server/cms/snapshot test/groupher_server/cms/press_test.exs test/groupher_server/cms/articles/binding_instances_test.exs test/groupher_server/cms/articles/bindings_test.exs test/groupher_server/cms/mentions_mg1_storage_test.exs test/groupher_server/cms/assets/usage_history_scope_test.exs test/groupher_server/review_bot/media_test.exs --seed 0 --max-cases 1
```

## Q · QueryBuilder（与 F 独立）

Scenarios 见[Q 与 Search 原生验收](business-scenarios.md#搜索与索引)。

[Q0–Q5 任务、字段语义与测试命令](query-builder.md)由专题统一维护。Q0 先建立真实调用和 SQL 基线，Q1、Q2 完成纯表达式及 Ecto 构造，Q3 和 Q4 分别验证 CMS 与 Accounts，Q5 交付操作矩阵和回归证据。无需等待 F5。

## S · 顶层 Search

### S0 · 协议与权限（可先启动）

S0.2～4 隔离验证基线 `e174a07d8`，临时加载 03 的 `fbe900b63` Expression 源码。仅编译 Search 和[测试夹具](../../backend/api/test/groupher_server/search/execution_test.exs)，ExUnit seed 621213，17 项通过。假来源同一领域批量发现、双来源建议及空范围各采样一次，Repo query Telemetry 均为 0 条 SQL，耗时依次为 17、83、63 微秒。夹具使用进程内数据和本地签名游标。领域实际 SQL、真实授权和引擎耗时分批核对。

Q1 合入后在 `0f5eee301` 复验。独立 test 库迁移至 20261226010102，执行 `MIX_ENV=test mix test test/groupher_server/search test/helper/query_builder/expression_test.exs test/groupher_server/pagi/params_test.exs --max-cases 1 --seed 621213`，33 项通过。新加文章、评论同社区同线程组合，验证混合范围中的票数条件、OR 和 NOT 整单拒绝。假来源的批量发现、双来源建议及空范围单次采样均为 0 条 SQL，耗时依次 1003、5935、44 微秒，包含首次加载。S0.3/4 只签收假来源合同，真实领域回调和索引分别在 S3、S4 验证。

首批见[入口盘点](../feature/search/README.md#s01-入口盘点)及[分页准备](../feature/search/roadmap/query-contract.md#分页与排序)。产品决策 A 已确认。独立分页只依赖 S0.1，Query、Ctx 和预算按 03 的 Q1 合同验证，S3.1～4 再接 Q2 和当前 Stats。S0.3 按声明检查回调，运行期批量发现只缩小资源范围。S0.4 在全部分支通过后选择直接或索引路径，保持可信入口，日志拒绝交 Monitor 审计一次。

07 协同旧刷新及 EventHub 来源的交接，11 负责 B4 同负载对照。联合切换前继续刷新，按来源确认接管、停消费和追平后再退出旧路径。

- [x] S0.1 按[字段矩阵](../feature/search/roadmap/execution-and-indexing.md#索引字段依赖)登记当前与目标用途、同步动作和排序差异。盘点 GraphQL、调用方选集、任务和配置，逐入口列出资源、可信身份、检索字段、分页和去向。确定 CMS、Accounts、Monitor 根门面的分工，标出禁用操作。无需等待 F 或 Q 完整交付。
- [x] S0.2 依赖 S0.1、Q1。按[查询合同](../feature/search/roadmap/query-contract.md)实现 Query、Ctx、独立分页与预算。覆盖 JSON 往返、未知版本、匿名 me、空范围、嵌套 NOT、无关键词逐分支限制、超限、外部列表注入。覆盖空或纯空白 contains、prefix 和嵌套 NOT，非法输入不执行检索。
- [x] S0.2 按[入口配置表](../feature/search/roadmap/query-contract.md#分页与排序)确定模式、页长、上限与 revision。复用 Pagi.from_input/2，在 Pagi 根门面增加 validate/3 委托。通过 mix lint.context 检查 Search 没有直接调用 Pagi.Params 的行为函数。用 A、B 不同配置覆盖全局省略社区、单选、多选及合法范围收缩，断言均取平台配置。另测列表和 Monitor 各取自己的配置，suggest 不分页。验证无显式配置的索引 Cursor 续页参数，省略 config_revision 通过，传 0 返回 invalid_config_context。

本地验收基线 `fbffa5c2c`，独立 test 库，seed 621213。原生 Search、Accounts、社区管理、日志和索引回归 42 项通过，补充 strict Context 根门面后复验 [Search 分页](../../backend/api/test/groupher_server/search/pagination_test.exs) 和 Pagi Params 共 8 项通过。原生回归使用平台和队列替身。A/B 范围收缩使用内存夹具，真实权限发现留给 S0.3，真实游标和授权分页留给 S3.4、S4.1。

从 backend/api 执行 `MIX_ENV=test mix test test/groupher_server/search test/groupher_server/pagi/params_test.exs --seed 621213 --max-cases 1`。单次调用采样仅覆盖 Search.prepare_pagination/2，Repo query Telemetry 记录 0 条 SQL。全局首调、列表、Monitor、索引首屏、续页、拒绝 revision 0 和 suggest 依次耗时 1882、1、0、0、1、2、0 微秒，含首次加载，低于计时分辨率记为 0。未测真实索引或负载。mix lint.context 和基于上述 SHA 的 mix lint.style 通过。

- [x] S0.3 依赖 S0.2。按[领域回调](../feature/search/roadmap/search-context.md#领域-provider-回调)实现静态注册。用假来源验证重复键和缺函数启动失败，分别验证 Offset、Cursor 返回页，候选列表返回命中，空列表零 SQL。未使用 Search 索引的资源只测声明的输入。对照 A/B/C 社区合法组合，切换身份、禁用模块后重验，记录批量发现 SQL 数。另按[跨社区反例](../feature/search/roadmap/search-context.md#跨社区能力)验证仅 A 启用 Doc 时 A+B 只查 A、B 单查被拒、越权 Log 或非法字段整单拒绝、合法空范围零检索。
- [x] S0.4 依赖 S0.3。用假来源验证 run、suggest、capabilities。按[执行规则](../feature/search/roadmap/execution-and-indexing.md)断言有无关键词的调用路径、分组限量、拒绝不支持的排序与 Offset、日志拒绝只审计一次。索引全文分别测试 nil 默认 Cursor、显式 Cursor 成功、显式 Offset 拒绝。领域直接分页按入口默认值及支持的显式模式测试。建议覆盖命中与超时并存、空组、预算耗尽，以及越权分支导致整单拒绝且零检索。按[建议分组](../feature/search/roadmap/query-contract.md#建议分组)断言所有来源超时或耗尽预算仍按序返回错误组，全部无命中只返回空组。验证直接路径透传 nil、索引路径自行分页。禁止出域时检查零外发。
- [x] S0.5 仅依赖 S0.1。固定索引夹具，包括完整键、绑定、修订、标题和正文。给出预期命中顺序、同分决胜和删除样本，供 S1 独立运行。

### S1 · 本地引擎与增强实验（依赖 S0.5）

**隔离验收。** 2026-12-26，基线 `361ccfcef`，未提交的[固定语料](../../backend/api/test/performance/search_s1/fixture.exs)、[PG 查询](../../backend/api/test/performance/search_s1/engine.exs)、[确认夹具](../../backend/api/test/performance/search_s1/provider.exs)和[原生用例](../../backend/api/test/performance/search_s1_test.exs)。从 backend/api 执行 `MIX_ENV=test SCENARIO_SQL_REPORT=1 mix test test/performance/search_s1_test.exs --include performance --max-cases 1 --seed 621213 --trace`，2 项通过，22.9 秒。PostgreSQL 14.23，专属 test 库。用例通过 Ecto migration 20991226006001 建表和两项索引，退出后撤销。另查 pg_class 与 schema_migrations，测试表和版本均为 0。

15 行语料的 10 组 Top 5 完整键与声明一致，含 3 个空集。用户 cker 命中 302、301。双绑定、同分、跨范围、删除标记和 2/2/1 分页均通过。初装 2 条 SQL、4.109 毫秒，重建 2 条 SQL、1.373 毫秒。表 8192 字节，索引 32768 字节。每组首轮 1 条 SQL，随后 20 次暖查询。首轮含首次加载和采样开销，未清空数据库及系统缓存。

| 关键词与范围       | 首轮 µs | 暖 p50 µs | 暖 p95 µs |
| ------------------ | ------: | --------: | --------: |
| 私有化 A           |    2188 |       308 |       532 |
| 私有化 A+B         |     533 |       223 |       325 |
| 私有化 B           |     383 |       208 |       269 |
| Docker部署 A+B     |     357 |       213 |       819 |
| GRAPHQL 查询超时 A |    5963 |       453 |      1992 |
| run A              |    1303 |       395 |       534 |
| deployment A       |     757 |       363 |       432 |
| 已撤回 A           |     391 |       160 |       242 |
| Docker部署 空范围  |     320 |       166 |       237 |
| 不存在的词 A+B     |     341 |       158 |       271 |

一万条同分文档装载 21 条 SQL、725.084 毫秒，表 1097728 字节，索引 614400 字节。每种分布用同一内存确认集合对照完整扫描、固定 100 条批取及 Search.run。完整扫描每组 100 条 SQL、10000 行，耗时 525.867～976.334 毫秒。后两条路径均取 5 条并预读 1 条。下表为单次 SQL 数、返回行数、总耗时毫秒。Search.run 受 500 个候选限制，标记「耗尽」时返回 budget_exceeded。

| 通过率 | 分布     | 固定批取              | Search.run                |
| ------ | -------- | --------------------- | ------------------------- |
| 100%   | 头部     | 1 / 100 / 3.931       | 1 / 6 / 16.659            |
| 50%    | 头部     | 1 / 100 / 4.711       | 1 / 6 / 7.424             |
| 50%    | 均匀     | 1 / 100 / 4.504       | 4 / 12 / 22.093           |
| 50%    | 尾部     | 51 / 5100 / 293.668   | 84 / 500 / 757.325 耗尽   |
| 10%    | 头部     | 1 / 100 / 6.834       | 1 / 6 / 6.050             |
| 10%    | 均匀     | 1 / 100 / 4.636       | 24 / 60 / 200.709         |
| 10%    | 尾部     | 91 / 9100 / 431.745   | 84 / 500 / 793.675 耗尽   |
| 1%     | 头部     | 1 / 100 / 5.594       | 1 / 6 / 5.529             |
| 1%     | 均匀     | 6 / 600 / 32.274      | 145 / 500 / 1437.092 耗尽 |
| 1%     | 尾部     | 100 / 10000 / 470.060 | 84 / 500 / 855.991 耗尽   |
| 0.1%   | 头部     | 1 / 100 / 5.129       | 1 / 6 / 6.200             |
| 0.1%   | 均匀     | 60 / 6000 / 362.031   | 84 / 500 / 716.396 耗尽   |
| 0.1%   | 尾部     | 100 / 10000 / 892.241 | 84 / 500 / 451.161 耗尽   |
| 0%     | 全部无效 | 100 / 10000 / 677.601 | 84 / 500 / 702.552 耗尽   |

**补批对照。** 2026-12-26，基线 `361ccfcef`。首批按需，后续 64、128，末批按剩余候选数截断。对照使用相同一万条语料和确认集合。旧策略和候选分别经过 Search.run，最小批 80 和增批模拟直接调用相同 PG 查询。每格为 SQL 数 / 返回行数 / 单次总耗时毫秒。首行含首次加载。500 行表示在预算内未能确认下一页，返回 budget_exceeded。单次耗时受调度影响，横向比较以往返与行数为主。

| 通过率 | 分布 | 原 Search.run        | 最小批 80         | 增批模拟         | 增批 Search.run  |
| ------ | ---- | -------------------- | ----------------- | ---------------- | ---------------- |
| 100%   | 头部 | 1 / 6 / 18.018       | 1 / 80 / 4.699    | 1 / 6 / 6.090    | 1 / 6 / 15.196   |
| 50%    | 头部 | 1 / 6 / 4.584        | 1 / 80 / 5.031    | 1 / 6 / 5.424    | 1 / 6 / 4.225    |
| 50%    | 均匀 | 4 / 12 / 20.887      | 1 / 80 / 4.309    | 2 / 70 / 10.432  | 2 / 70 / 9.730   |
| 50%    | 尾部 | 84 / 500 / 848.959   | 7 / 500 / 36.082  | 6 / 500 / 30.981 | 6 / 500 / 32.412 |
| 10%    | 头部 | 1 / 6 / 4.549        | 1 / 80 / 5.000    | 1 / 6 / 6.050    | 1 / 6 / 3.994    |
| 10%    | 均匀 | 24 / 60 / 169.630    | 1 / 80 / 5.187    | 2 / 70 / 11.177  | 2 / 70 / 10.854  |
| 10%    | 尾部 | 84 / 500 / 495.950   | 7 / 500 / 40.039  | 6 / 500 / 35.951 | 6 / 500 / 31.156 |
| 1%     | 头部 | 1 / 6 / 4.158        | 1 / 80 / 4.400    | 1 / 6 / 4.054    | 1 / 6 / 5.141    |
| 1%     | 均匀 | 145 / 500 / 1154.949 | 7 / 500 / 224.003 | 6 / 500 / 55.724 | 6 / 500 / 31.049 |
| 1%     | 尾部 | 84 / 500 / 826.138   | 7 / 500 / 35.526  | 6 / 500 / 31.428 | 6 / 500 / 33.381 |
| 0.1%   | 头部 | 1 / 6 / 4.933        | 1 / 80 / 4.637    | 1 / 6 / 4.283    | 1 / 6 / 4.157    |
| 0.1%   | 均匀 | 84 / 500 / 751.255   | 7 / 500 / 43.585  | 6 / 500 / 33.945 | 6 / 500 / 35.976 |
| 0.1%   | 尾部 | 84 / 500 / 449.513   | 7 / 500 / 44.059  | 6 / 500 / 37.022 | 6 / 500 / 31.997 |
| 0%     | 头部 | 84 / 500 / 502.787   | 7 / 500 / 54.285  | 6 / 500 / 31.499 | 6 / 500 / 30.948 |

采用增批。首批命中时仍只取 6 条，稀疏分布耗尽 500 条时最多 6 次抓取。10% 均匀分布比最小批多一次往返，少传 10 条。过量命中按原序仅保留交付及预读所需项，游标绑定最后交付项。建议首批按组限量，补足后停止。0.1% 头部第二页仍须证明是否有下一页，耗尽后拒绝。正常回归 38 项和 S1 2 项通过，S1 用时 15.2 秒，表与迁移记录均已回收。待验 Search.Index、执行测试、S1 用例的 Git blob 依次为 `4e1e99ba0`、`98323270d`、`a20eb9e15`。

在 `7f2d8f55b` 复验 Search、QueryBuilder 和 S1 共 47 项，17.1 秒通过。NUL 和越界整数在发现能力或检索前整树失败。50% 尾部分布同轮 Search.run 耗时 32.327 ms，独立增批对照出现 280.246 ms 单次尖峰。两者均为 6 次抓取、500 条候选。保留批取次数上限，耗时分布留给 S4.1 与 B4 复测。

**准入。** 固定语料和 PG 基础查询可供 S2.1 设计使用。S4.1 与 B4 需复验真实授权、批次成本和补取。独立夹具未覆盖真实 Gate、并发容量、冷缓存和增量拒旧。

- [x] 使用独立测试表和 S0.5 夹具，记录建表、填充、索引和清理脚本。S1 交付纯 PG 查询及测试数据，正式存储从 S2.1 开始，S2 与 S4 分别重测来源成本和完整授权请求。首先在无可选扩展且断开外部服务的 PG 上实现基础查询。准备带预期目标 ID 的固定语料，覆盖“私有化”“Docker部署”“GraphQL 查询超时”、用户名中段、同名内容、重复标题及无结果。
- [x] 基础规则为规范化空白、英文大小写折叠并验证原生英文 FTS、中文连续子串、混合词逐项 AND。用户名中段和完全相同标题进入 Top 5，精确标题优先于仅正文。固定夹具将预期 ID 写进断言。
- [x] 基础样例命中预期可见资源，过滤和排序与夹具一致。记录首轮和暖查询、Top 5 召回、p50/p95、索引体积、写入和重建耗时。引擎特有参数留在实现内部。
- [ ] 冷缓存对照留到可独立控制数据库与系统缓存的测量环境，记录清理方式与恢复条件。
- [x] 用 10,000 条候选覆盖 100%、50%、10%、1%、0.1%、0% 通过率。中间比例分别测试有效项集中在头部、均匀分布和集中在尾部。模拟领域过滤，记录扫描量、批次、SQL 次数和耗时，保留夹具供 S4.1 复测。

可选研究单独报告。按[性能对照](../feature/search/roadmap/execution-and-indexing.md#性能对照)比较 PG JOIN，或替换分词与检索实现。记录 PG 版本、环境、查询集和结果差异，不作为后续任务的验收条件。

### S2 · CMS.Artiment 索引

Scenarios 见[S2.3 真实来源隔离联验](business-scenarios.md#搜索与索引)。

- [x] S2.1 本地独立存储依赖 S1 纯 PG 基础查询、S0.4。按[文档与变更](../feature/search/roadmap/execution-and-indexing.md#文档与变更)建立 search.documents 和 search.index_state。独立测试库 PostgreSQL 14.23 通过空表迁移、回滚、重迁和有终局行时拒绝回滚。双绑定、迁回新实例、交叉修订、旧写、并发首次写入、重建阻断和稳定排序已覆盖。slug 变化的真实来源验证留给 S2.2。

  [独立存储用例](../../backend/api/test/groupher_server/search/documents_test.exs)以 seed 621213 运行 11 项通过。按 1、10、50、100 条批量写入，首次插入各 3 条 SQL，更新各 4 条。单次采集的查询耗时合计分别为 6471、1155、2923、4307 μs 和 2049、1366、4026、19600 μs。仅计 SQL 查询耗时，夹具修订不代表真实 CMS 来源成本。备份恢复、真实来源锁与索引取舍待后续演练。

- [ ] S2.2 依赖 S2.1、F1.3。CMS 根门面提供 scan_keys、documents。用同一文章的公开版与草稿、受平台 ReviewBlock 限制的评论、批次边界验证枚举和 project 选版。对照 F0 校验新文档的身份、绑定、标题、纯文本与来源修订。确认真实删除与读取错误分开，记录批量 SQL 排除 N+1。
      [本地来源对照](../../backend/api/test/groupher_server/cms/search_artiments/documents_test.exs)、[FrontDesk 投影](../../backend/api/test/groupher_server/cms/front_desk_project_test.exs)和公开正文用例以 seed 621213 联测 25 项通过。公开版与草稿、双绑定、平台审核、评论删除、空正文与缺失投影已覆盖。文章恢复后重现已发布内容，已删除评论仍保持终局。已发布 Doc 缺失正文或选版错配时整批失败，真实审核与撤回保留 withdrawn 语义。Doc 与同绑定评论共 4 条 SQL，复验查询耗时合计 35050 μs。1、10、50、100 个 Post 评论键各 4 条 SQL，复验耗时 32904、31194、32031、30322 μs。另一次单键采样为 258365 μs，后续需测分布。真实逻辑实例、修订、slug 变更和终止范围仍待联验。

- [ ] S2.3 依赖 S2.2 和 EventHub E3/E4，E5 后按 E6.2、E6.4 对应来源在隔离环境验证真实发布事务。不等 E6.5 或 E6 整体完成，不切换正式索引写权。扩展[现有用例](../../backend/api/test/groupher_server/cms/search_artiments/outbox_test.exs)。控制两个 Worker 的提交顺序，验证事务回滚、部分失败重试、重复写、旧写晚到、删除和允许重新发布时的更高修订写入。按[变更表](../feature/search/roadmap/execution-and-indexing.md#文档与变更)覆盖父文章取消发布和重新发布、删除、解绑、适用资源的社区限制。分别验证评论平台 ReviewBlock 生效与解除、评论删除和销毁。解除审核限制不得恢复已删除或销毁的评论。验证受影响键全量更新，其他绑定不变，仍受限制的子项不复活。对照 1、100 和 10,000 条评论的父文章变更，记录事务 SQL 次数、耗时、事务写行数、锁、WAL、范围事件数、受影响键数与同步批次，排查逐评论 SQL。分列请求至响应耗时、事务耗时、提交至全部键同步完成耗时，保存 T1 到 T2 的延迟夹具供 S4.1 使用。
- [ ] S2.3 用 10,000 条评论复测取消发布后立即重新发布。按[乱序写入步骤](../feature/search/roadmap/execution-and-indexing.md#文档与变更)让一批旧撤回在新修订写入后落库，断言重叠键非空、新修订及内容不被覆盖、受限或已删除评论不复活。
      [Post 隔离 EventHub 接收](../feature/search/README.md#s23-隔离-eventhub-接收)已有独立装配，覆盖来源事务登记及幂等交接、暂停积压、真实领取恢复、终局先于旧领取执行及拒旧。尚无正式命令/事件注册、评论范围扫描和正常负载追平证据；不替代 E6.2、E6.4 及 S4.2/E7.3/B4 门槛。
- [ ] S2.4 依赖 S2.3。实现 mix search.rebuild。按[停机重建](../feature/search/roadmap/execution-and-indexing.md#停机重建)对照 S2.3 各关键状态下夹具独立声明的业务预期、增量快照与全量结果。禁止用生产索引逻辑推导预期，三方的有效键、绑定、修订、检索内容必须一致。注入批次失败后从头重跑，旧任务不得复活已删项。断言失败时 rebuild_id 不变，成功时更新。
- [ ] S2.4 在清空索引前和重建后分别运行 S1 真实关键词查询。按停机重建样例逐键验证编辑后旧词消失、新词出现、保留词仍命中，取消发布、重新发布及删除后均符合夹具预期。
      独立前置切片见[停机命令](../feature/search/README.md#postgresql-索引停机重建)和[来源事务对照](../../backend/api/test/groupher_server/cms/search_artiments/revisions_test.exs)。命令对隔离索引执行分批重建、终局历史枚举、批次失败回滚和 `rebuild_id` 切换。夹具直接对 `search.documents` 执行 S1 的 PostgreSQL 排名和匹配，分别检查编辑、撤回、重发和删除。正式 S2.4 仍待 S2.3 的真实增量接线与联验。

### S3 · 领域执行（各项并行，依赖 S0.4 和 Q2）

本地对照以 `3aac35ea2` 为基线，seed 621213。Search、QueryBuilder、现役用户与社区日志、CMS 选版、绑定及 FrontDesk 共 106 项通过，13.1 秒。SQL 仅记录查询耗时，不包含队列和编码。应用入口切换仍归 S4.2。

- [ ] S3.1 Accounts 用户。用同一身份和关键词分别验证 global_search、editor_reference、mention。由可信入口设置 purpose，按领域发现及提及权限先过滤再排序限量。用前 15 个全局候选均不可提及、下一位可提及的夹具证明 UI2 不依赖前端过滤。按授权范围查 login 和 nickname，断言中段匹配、私有字段拒绝和本域执行 SQL。
- [ ] S3.2 CMS 社区。验证查社区与查社区内资源相互独立，双社区选择、改名和空范围不串数据。
- [ ] S3.3 [Monitor](../../backend/api/lib/groupher_server/monitor.ex) 日志。先核实真实字段，再验证社区、平台、跨社区和归属未知的允许与拒绝审计。模拟替换存储后调用方保持不变，全局建议不触发日志检索。

  [用户和社区](../../backend/api/test/groupher_server/search/directory_test.exs)覆盖同身份三用途、前 15 位排除、有权限的下一位、字面量中段、空范围、改名、撤权及混合建议。用户建议 1 条 SQL，分页 2 条，复测分别为 581、628 μs。提及名单由可信夹具提供，正式入口待提供用途和来源权限凭证。

  [日志](../../backend/api/test/groupher_server/search/logs_test.exs)覆盖真实社区和平台授权、未知范围、跨社区拒绝、权限撤销、同时间续页和单次审计。首次发现与执行前复核分别核对用户、社区 Gate、平台权限和社区管理关系。仅取社区 ID，省去仪表盘和生命周期预加载，首屏从 14 条 SQL 降为 10 条，复验 2800 μs。日志读取和审计写入各 1 条。存储替换对照中，发现后撤权阻断读取且仅记一次拒绝。换身份、范围或篡改游标均拒绝。

- [x] S3.4 CMS.Artiment 领域查询。通过 CMS 根入口按 type/thread 选择文章或评论，由领域建立 Gate 范围与绑定，再经 QueryBuilder 和 Pagi 执行。用无关键词状态、标签、近七天评论及投票阈值测试；只开放实际支持字段。验证双绑定隔离、精确总数、同分翻页、无索引仍能执行结构化查询。

  [结构查询](../../backend/api/test/groupher_server/search/structured_test.exs)覆盖公开镜像、移动合并、双绑定、标签、公开状态、评论七天窗口、零票、阈值及 NOT、OR 缺证拒绝。票数筛选 4 条 SQL，复测 29698 μs。当前只提供公开单类型、单线程结构分支。全文与索引确认等 S4.1，真实修订及来源交接等 E5 后 E6.2、E6.4 和 S2.3。旧刷新退出依赖 E6.5、E7.3 和 B4 联合验收。

- [x] S3.4 以真实 CMS 查询验收下表中的直接分页配置、返回键及精确错误；索引行留给 S4.1。票数夹具按稳定顺序设置 11、9、30、10，最低 10 票、每页两条时先交付第一和第三条，再续取第四条；建议只交付前两条。真实移动合并后，run 与 suggest 均只保留当前绑定。通过 Dashboard 命令关闭 Docs 后，保留原调用上下文再次执行，run 与 suggest 都拒绝，且各只执行一条社区能力查询。

  基线 `d8f838249`，独立 PostgreSQL 14.23 测试库，seed 621213。Search 与 CMS 文档来源回归 60 项通过。票数 Offset、Cursor 首屏、续页和建议分别执行 4、3、3、3 条 SQL；Offset 多一条总数查询。关闭 Docs 后 run 和 suggest 的单次能力查询分别为 280、197 µs，没有内容回读。另复验 S1 固定语料的 10 组真实词查询，每组首查 1 条 SQL，实验表验收后撤销。正式的 Artiment 全文引擎、S2.4 重建和消费滞后时的逐项确认不属于该对照。

| 路径及输入            | 配置                     | 验收                                                                                                                                                                                      |
| --------------------- | ------------------------ | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 直接查询，nil         | 无显式配置               | 默认 Offset 成功，无 invalid_config_context                                                                                                                                               |
| 直接查询，nil         | 自定义默认 Cursor 和页长 | 使用资源模式和页长                                                                                                                                                                        |
| 直接查询，显式 Offset | 无显式配置               | 无 revision 成功，附带 0 拒绝                                                                                                                                                             |
| 直接查询，显式 Cursor | 资源有配置               | 当前 revision 成功，过期返回 config_mismatch，缺失返回 invalid_config_context                                                                                                             |
| 索引全文，nil         | 社区默认 Offset          | 首屏 Cursor 取平台页长，候选确认不调用领域分页。用真实首屏游标续页，省略 config_revision 时两页拼接与预期顺序一致，显式传 0 返回 invalid_config_context。仅改社区分页偏好后全局游标可续页 |

### S4 · 候选确认与入口切换

Scenarios 见[S4.1、S4.2 放量前验收与 S4.3 删除后复跑](business-scenarios.md#搜索与索引)。

- [ ] S4.1 依赖 S2.4 和 S3.4。复用 S3.4 的基础授权与过滤，实现 CMS.search/3 的列表分支。用所有文档均命中同一词的夹具，对照相同过滤下的可见键。验证乱序回读、同分、双绑定、撤权、正文已修改、筛选不符。核对授权后的摘要、作者和定位，旧版本不得生成高亮。按普通成员、管理员顺序读取，断言索引和任务队列未变化，数据库失败返回错误。
- [ ] S4.1 用同步屏障固定撤权顺序。发现 Doc 后撤销资源权限，run 和 suggest 整单拒绝且零检索。召回后、CMS 确认前撤销单条访问权，只排除该项，其他合法结果保留。另测仅撤销读者 A 对目标的访问权，撤权后固定索引与队列基线。A、B 先后调用两个入口，A 不见目标，仍有权限的 B 命中同一键，期间不消费任务，读取未改变基线。复用 S2.3 延迟夹具，暂停 EventHub 索引消费，在 T1 后验证旧候选仍命中索引但两入口均不返回其正文、摘要或高亮，再恢复消费并确认 T2 撤回完成。
      [隔离候选确认](../feature/search/README.md#s41-隔离候选确认)先覆盖 Article/Doc 的真实 PG 召回和 Gate 确认：公开改版冻结旧索引、召回后撤回、读者撤权、模块关闭，以及显式恢复投影。已冻结夹具的索引和 Outbox 可据此核对读取没有写入；正式 EventHub 消费暂停与追平仍依赖 S2.3 将修订与后台交接接入正式事务。
- [ ] S4.1 执行 S3.4 表中的索引对照项，同批验证 run 与 suggest 共用确认路径。建议只取轻量字段和组上限。按[候选分页](../feature/search/roadmap/execution-and-indexing.md#候选分页)复测 S1 分布和查询成本。前 100 条无效仍取到第 101 条。覆盖不足一页、恰满一页、多一条、预读未消费、预算耗尽。逐页拼接与完整授权顺序一致，换身份、重建或改排序规则后旧游标失效。
- [ ] S4.1 用同一查询、数据和索引分别以匿名、成员、社区管理员执行。核对各自可见键，记录通过率、补取批次、Gate SQL 次数、业务耗时及额外正文和关联读取。用仅有顶层 text 的夹具断言 CMS 确认 SQL 不再做正文全文匹配，另测显式结构过滤仍生效。验证成功重建后旧索引游标被拒，新游标正常，直接分页不受影响。
- [ ] S4.2 依赖 S4.1 和 S3.1–S3.3。先完成[排名与统计回读](../feature/search/roadmap/query-contract.md#排名与统计回读)决策和 B4 对照，按[联合切换](interaction-search-eventhub.md#search-联合切换)与 E6.5 和 E7.3 中冲突的索引路径交接唯一写权。按来源记录接管、停消费后积压及恢复追平证据，作为索引型订阅放行依据。按 S0.1 清单切换 GraphQL、调用方、任务和配置。检查 Schema、命名、复杂度、匿名和拒绝路径。更新[GraphQL 测试](../../backend/api/test/groupher_server_web/query/cms/search_test.exs)，省略分页的索引请求改验 Cursor、下一页和实际命中，移除对 totalCount 的依赖。核对 GraphQL 续页变量没有回传内部 revision 0。验证多源建议分组和单源分页，禁用来源不能借保存的查询访问。

- [ ] S4.3 依赖 S4.2。清除未引用的旧引擎分支、配置和任务；新测试承接原检索与 Outbox 断言。更新 [Search README](../feature/search/README.md)。

### S5 · 后端与已有入口验收（依赖 S4.3）

Scenarios 见[S5 复核正式入口证据](business-scenarios.md#搜索与索引)。

- [ ] 已有 GraphQL 搜索、Monitor 跑真实请求。记录入口、身份、输入、预期、返回 ID、分页与拒绝审计、SQL 及耗时。用合同测试验证 editor suggest、禁用模块、无关键词 View 换用户执行和客服受限身份，标明尚未验证的产品入口。
- [ ] 单独记录已实现、已测、待验。以下新增 UI、Saved Views CRUD、订阅、Deck、报表和 AI 推理不阻塞 S5。

### M1 指定资源匹配

Scenarios 见[M1 夹具与 Subs S4 真实来源复跑](business-scenarios.md#订阅与渠道)。

- [ ] S4.1 后按[单资源匹配合同](../feature/search/roadmap/query-contract.md#单资源匹配)验证六类结果，覆盖跨社区、双绑定、me、时间锚点、失权、索引落后和重建。对比同键检索结果和实际授权，不允许用列表首页判断未命中。
- [ ] 命中和失配都按候选键核对实际输入凭据。正文与索引修订不变时单改标签、状态，校验能识别过期输入。按字段列出直接或索引路径、变化来源、旧新影响键、权威版本与可证明的变化区间、权限、同键等价与复核方式，缺失时禁止用于话题订阅。M1 不负责恢复 Match 或判断跨版本等价。
- [ ] 在隔离环境按 [Subs S4](subs.md#s4-话题订阅)的夹具跑反序与混合负载。M1 交付后再验收真实规则、命中交接和提醒。普通 Search S5、Subs S2/S3 可独立交付。正式交付 batch_match。每资源 1、100、1,000、10,000 条候选，测正文读取与规范化次数、SQL 和尾延迟。对照单项及同键检索，混入不同 me、非法规则、索引专属条件和 H1→H2→H1，禁止跨权限共享或伪造连续等价。

- [ ] M1 验证[匹配语义变化](../feature/search/roadmap/query-contract.md#匹配语义变化)。同一正文更换分词规则或 Provider 后，旧凭据不可误用，不触发历史扫描。用夹具对照同一目标新旧时间锚点结果不同，区分字段永久下线和临时不可用，禁止静默删减谓词。M1 不依赖真实订阅。Subs S4.4/5 联验旧锚点恢复、条件停用和站内资格终止，S5 再验邮件。区分权限读取异常与确认不可访问。用 OR、NOT、NULL 和不同 me 对照同键结果，候选可多取但不能漏取。

M1 交付的夹具不证明线上索引持续更新。按[单资源匹配](../feature/search/roadmap/query-contract.md#单资源匹配)在 S4.2 前后各验证一次能力声明。切换前仅开放已验证的直接条件，切换后按对应索引的接管及追平证据放行依赖字段。验证混用未开放字段时整条规则被拒。

[Post 直接匹配切片](../feature/search/README.md#m1-post-直接匹配)先核对 `type`、`thread`、`title`、`state`、`tag` 的同键直接条件和实际输入凭据。标签关联或生命周期变化不以正文修订代替；失权无凭据，未知目标版本不能判失配。未开放全文、统计字段或时间触发条件。正式订阅变化来源、连续性、规模及 S4.2 接管后的字段放行仍待验证。

## UI · 后续前端接入（独立于后端交付）

```text
S5 -> UI0 -> UI1 / UI2 / UI3 / UI4
        |                       |
        +--> UI5 ---------------+--> UI6 (UI4 + UI5)
```

- [ ] UI0 依赖 S5。共享 Query 编解码和请求 Hook，按身份、社区及能力隔离结果；用乱序响应、切换社区、游标失效验证取消和重新加载。对索引首屏和续页捕获实际请求，确认续页传首屏游标且不附带 config_revision。
- [ ] UI1 依赖 UI0。编辑器双左括号触发跨类型引用，限定 Doc 后不混入用户；选中评论应跳到正确父路径和编号，撤权后不展示旧预览。
- [ ] UI2 依赖 UI0 和 S3.1 的提及范围验收。@ 仅列允许提及的成员，验证键盘选择、取消以及同名账号的稳定身份。
- [ ] UI3 依赖 UI0。标题输入防抖和相似问题建议，验证过时结果不覆盖、可打开已有问题、失败仍可发帖。
- [ ] UI4 依赖 UI0。“全部”按来源分组预览，“查看更多”携带本组条件独立分页。验证全空展示空态、全失败展示错误，用户组超时时文章组仍可打开。不得显示虚假总数或擅换分页模式。
- [ ] UI5 依赖 UI0。固定菜单与命令面板消费模块能力；关闭模块后移除菜单候选、引用类型与筛选选项，直接请求仍被拒绝。
- [ ] UI6 依赖 UI4、UI5。按资源与社区生成筛选器。验证字段限制、组合条件、无关键词筛选、保存定义往返及能力变化后的错误提示。

按[场景指南](../infra/tooling/acceptance/scenarios.md)登记真实入口。每项在 /home/xx 留存操作、身份和实际结果，跨社区差异另用受控夹具验证。只有真实交互通过才能登记为产品端到端通过。

## 验证命令与证据

实施时按[验证指南](../infra/tooling/validation.md)准备隔离测试库，在 backend/api 执行。新测试须随对应任务创建。目录迁移后的测试命令同步更新。

```bash
# F0 / F1
mix test test/groupher_server/cms/front_desk_test.exs test/groupher_server_web/query/cms/comments/comment_body_sql_test.exs
mix test test/groupher_server/cms/front_desk_project_test.exs
# F2
mix test test/groupher_server/cms/mentions_current_contract_test.exs test/groupher_server/cms/mentions_doc_comment_joint_test.exs test/groupher_server_web/query/cms/artiment_mentions_test.exs
# F3
env -u PRESS_INTERNAL_URL MIX_ENV=test mix test test/groupher_server/cms/press_test.exs test/groupher_server/cms/press/projection_test.exs test/groupher_server/cms/front_desk_project_test.exs --seed 621213 --max-cases 1
# F4
mix test test/groupher_server/cms/artiment_review_test.exs test/groupher_server/cms/review_regression_test.exs test/groupher_server/cms/assets test/groupher_server/review_bot/media_test.exs
# F5 组合检查
mix test test/groupher_server/cms/snapshot test/groupher_server/cms/mentions_graph_query_test.exs
# S2.3，旧用例迁移后使用目标路径
mix test test/groupher_server/cms/comments/review_blocks_test.exs test/groupher_server/cms/search_artiments/outbox_test.exs
# S0–S5，按新增和变更路径选择
mix test test/groupher_server/search
mix test test/groupher_server/monitor/logs_lifecycle_round3_test.exs
mix test test/groupher_server_web/query/cms/search_test.exs
mix graphql.check_pagi_complexity
# 变更后端时
mix compile --warnings-as-errors
mix lint.style
mix lint.context
```

每批按[后端 SQL 与性能验收](../../.agents/skills/backend-sql-performance/SKILL.md)记录同一输入的版本、行数、查询数、总耗时、最慢查询和拒绝路径，区分已有读取与新增投影。根目录运行 pnpm docs:check 和 git diff --check。迁移涉及存储时补迁移演练和重建验证。失败记录首个不一致的资源身份、版本和阶段，禁止把敏感正文写入证据。
