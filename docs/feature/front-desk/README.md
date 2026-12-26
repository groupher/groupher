# FrontDesk

> 状态：current

F1、F3、F4 已实施，F2 与 F5 待联合切换 · [FrontDesk.project/2 合同](roadmap/project.md) · [跨模块任务与验收](../../migrations/frontdesk-project-search.md)

### 已选版本的字段投影

调用方先通过领域读取取得授权数据，再调用 `FrontDesk.project(article, [:identity, :locator, :plain_text])`。CMS 内部直接用 `CMS.FrontDesk.project/2`。成功仅返回请求字段。字段不支持、未加载或输入损坏时整单失败，错误详情包含字段与原因。投影不发起查询。

Article 详情沿用读取时选定的 Snapshot 和社区绑定。Lite 仅开放摘要字段，Doc 详情允许空 subtitle。Comment 的读取构造处标记正文选列，只有明确选取版本才能读取 version。裸局部 Struct 的默认 version 和 toc 不作为选列证据。评论定位要求已加载且匹配的父文章绑定。

正文命令持有本次选版和原始 JSON。Press 从已授权详情读取公开格式和绑定标签。文章审核读取同一 Snapshot 的纯文本和图片关系，发布与绑定保留历史图片，Doc 发布与重审限定有效图片。WorkingCopy 在资源写入事务中保留结构候选的重复位置。

F2 与 F5 的独立联验中，评论创建、回复和编辑一次投影 `version`、`body_hash`、`plain_text` 和 `written_references`。`CMS.Comments.Mentions.created/4` 和 `update/3` 返回 `%{selection: selection, review: review}`；命令使用 `review` 注册或冻结审核，并在同一事务内调用 `CMS.Mentions.capture_in_transaction(selection)` 再核验绑定与版本。审核保留原始 JSON 的 `original` 路径，异步审核以冻结的版本和哈希匹配正文。正式切换须与 05 的入口清理和通知切换协调，具体结果见[组合验收](../../migrations/frontdesk-project-search.md#f5-独立联验)。

[投影实现](../../../backend/api/lib/groupher_server/cms/front_desk/project.ex) · [评论选列](../../../backend/api/lib/groupher_server/cms/front_desk/comment.ex) · [回归样例](../../../backend/api/test/groupher_server/cms/front_desk_project_test.exs)

资源引用由根 FrontDesk 委托领域读取；修改 Article 或 Comment 的返回形状时，同时检查单项、批量和读取模式。 [根入口](../../../backend/api/lib/groupher_server/front_desk.ex) · [Article 读取](../../../backend/api/lib/groupher_server/cms/front_desk/article.ex) · [CMS 读取测试](../../../backend/api/test/groupher_server/cms/front_desk_test.exs)

本文是 FrontDesk 的唯一当前合同。V1–V3 保留设计和实施历史，不需要组合多个版本才能判断新代码。

> 2026-11-20 工作区已实施：[Article 读取统一与版本接口](../../migrations/frontdesk-article-unification.md)。普通读取统一返回带当前社区的扁平 Article；ArticleView/with_community 已删除；指定 Snapshot、WorkingCopy 有独立入口。读取 mode 使用 `:admin`，内部 policy mode 使用 `:owner`。命名迁移覆盖 Article、Community、Doc、Comment 和 ArticleLog；Community 的 Admin 读取允许所有者或 Admin，owner 仅所有者，并修正 `Communities.fetch` 将 owner 请求扩大为 admin 的转换。Article public 批量接受 actor，但不改变公开可见集合。发布记录见上述迁移文档。

FrontDesk 负责 User、Community、Article、Comment 等顶层资源的稳定读取、Article/Comment 有界批量读取，以及少量稳定业务关系。

单资源/批量转发与 list/pagi Query 的已确认边界、现存绕行和待实施验收见
[FrontDesk 与 Query 收口计划](../../migrations/frontdesk-query-convergence.md)。该计划不表示现有调用已全部符合合同。

```text
GraphQL / application / cross-domain caller
  -> GroupherServer.FrontDesk
  -> Accounts | CMS root Facade
  -> owner-internal FrontDesk
  -> Gate scope / stable lookup / Repo
```

## 当前规则

- Web、Job 和跨 Context caller 只能调用 Root FrontDesk 或目标 Context 根 Facade；
- Root FrontDesk 只负责稳定 API、参数分发和领域委托，不直接实现 CMS/Accounts 读取规则；
- Context 内部使用自己的 FrontDesk seam，不绕行 `CMS -> Root -> CMS`；
- internal FrontDesk 虽然是 Elixir public module，架构上只允许所属 Context 内部调用；
- 单资源 API 必须明确 `public | admin | internal` mode、actor、locator 和 fail-closed 行为；Article 内容版本由 FrontDesk 默认选择，指定版本使用独立入口；
- `view` 只选择该资源 owner 定义的稳定结果形状，不改变授权、mode 或 locator 语义；
- transport 已解析为 canonical struct 后，下游不得无理由降级为 ID 再做通用 lookup；
- transaction/Gate callback 可以为锁和权限重新加载 canonical resource；
- async effect 可以按稳定 ID 重新加载当前 authority；
- FrontDesk 不拥有 mutation、transaction lock、产品专用 projection builder 或产品专用 workflow；稳定的单资源
  projection 可以由资源自己的 FrontDesk 实现拥有。
- `CMS.FrontDesk.article(ref)`／`comment(ref)` 读取单项，传入列表时批量读取。Article 普通读取返回 `%Article{}`，公开路径按所选公开版本填充内容并带当前 Community；`article_snapshot`、`article_working_copy` 独立读取指定版本。Article 列表和分页中的条目也使用 Article。批量输入上限、顺序和错误见下表和 [CMS.FrontDesk 列表分发](../../../backend/api/lib/groupher_server/cms/front_desk.ex)。SQL/Gate 实现在 Articles/Comments 所属 Query，FrontDesk 转发。`:internal` 结果不表示对匿名读者公开，不得直接展示给 GraphQL。

### 单篇文章与评论正文

根入口统一为 `FrontDesk.article`、`FrontDesk.comment`，跨 Context 委托使用
`CMS.front_desk_article`、`CMS.front_desk_comment`；CMS 内部继续使用 `CMS.FrontDesk`。

| 入口                                   | 返回合同                                                                      | 适用场景         |
| -------------------------------------- | ----------------------------------------------------------------------------- | ---------------- |
| `article(ref, actor, opts)`            | 默认返回当前发布详情，包含正文、作者、标签和请求社区                          | 发布详情         |
| `article(ref, actor, view: :identity)` | 只选择文章 ID、thread、请求绑定的 inner_id 和请求社区，不加载正文、作者或标签 | 只消费身份的读取 |
| `article_lite(ref, actor, opts)`       | 复用 `Articles.Pagination` 的 `ArticleLite` 选择器与列表投影，不含正文        | 单项列表摘要     |
| `comment(path, actor, view: :body)`    | 只选择评论编号及正文文档；文档携带正文版本                                    | 编辑框正文       |

`mode` 决定准入，`view` 决定返回字段。公开和管理模式下，文章 UUID 读取必须提供
`community: community`，与公开路径使用相同 Gate Scope。查询直接按 UUID 和请求社区定位，
同时取得绑定编号，不先查编号再按公开路径重读。没有请求社区的可信 `:internal`
读取仍返回内部 Article 身份；指定 `view: :identity` 时忽略关联预加载。
`article_lite` 仅接受 `:public`、`:admin`，字段与对应列表条目一致。
有界批量读取保持下表合同，本轮单项 `view` 不扩展到批量输入。

GraphQL 编辑框使用 `commentBody`，提及正文使用 `mentionedComment`；二者返回
`CommentEditorContent`、`MentionedCommentContent`，分别只暴露编号、JSON 与版本，或编号与 HTML。提及读取保留 Mention 关系、请求社区和
Comment Gate 校验；两者均不进入 `Comments.InteractionResponse`。
评论深链接继续使用完整 `oneComment` 和 `CMS.comment_view`，保留互动组装。
草稿和历史版本仍分别使用 `article_working_copy`、`article_snapshot`。

SQL 回归在 `cms/front_desk_test.exs`、`comments/comment_body_sql_test.exs` 和
`cms/artiment_mentions_test.exs` 中采集请求及其关联任务的 Repo Telemetry，检查实际 SQL
来源和字段。SQL 次数减少不表示端到端 p95 已改善。Article 发布提及直接消费所选快照；
浏览统计使用身份读取并保留锁内重新确认。举报定位使用组合的评论身份读取，
保留父文章和评论各自的 Gate 与错误合同。发评论入口未在这次读取收口中迁移。

`CMS.FrontDesk.artiment_status(community, locator)` 读取单项标题、URL 和正文状态；传入已解析资源身份列表时，批量返回按输入 `key` 索引的状态供图节点组装。业务调用不传数据库超时；单项与批量都不要求存在 Mention 边。

Doc 的公开路径按请求社区与绑定解析，再读取已选的公开内容。目录发布、历史版本和回滚由 [Docs 发布入口](../docs/README.md)说明。

批量返回形状与错误：

| 入口                                             | 输入                             | 成功项                                                 | 超过 100 个输入         |
| ------------------------------------------------ | -------------------------------- | ------------------------------------------------------ | ----------------------- |
| `CMS.FrontDesk.article(paths)`                   | Article 公开路径                 | `%Article{}` 列表（每条带对应 Community）              | `:batch_limit_exceeded` |
| `CMS.FrontDesk.article(ids, mode: :internal)`    | 稳定 Article ID                  | Article identity structs；不保证已加载内容或 Community | `:batch_limit_exceeded` |
| `CMS.FrontDesk.comment(paths)`                   | 带父 Article 路径的 Comment 路径 | `%{comment, article, thread}`                          | `:invalid_body`         |
| `CMS.FrontDesk.comment(ids, mode: :internal)`    | 稳定 Comment ID                  | `%{comment, article, thread}`                          | `:invalid_body`         |
| `CMS.FrontDesk.artiment_status(community, refs)` | 已解析的 Artiment 身份列表       | 以输入 `key` 为键的状态 map                            | `:invalid_body`         |

四种模式都省略无效或不存在的项，保留有效输入的顺序与重复项；空列表返回空列表。不支持的 mode 返回 `:invalid_body`。公开读取按目标及 Comment 父级的 Gate 状态过滤，内部模式只供可信 Command/维护流程核实身份，绝不可直接投影到公开 GraphQL。

特殊能力必须回到 owner，例如 ViewTracker lock、Article Insights、Revision projection；不能因为它们读取资源
就继续堆进 FrontDesk。

详细的 transport、canonical reload 和异步 reload 分类见
[Resource Loading Boundary](../../architecture/resource-loading-boundary.md)。

## 历史记录

[演进记录索引](roadmap/README.md)

提及评论读取允许两种请求社区关系：父文章绑定在该社区，或者有 endpoint 可通过该社区的提及边到达。社区归属检查允许已绑定父文章通过，最终读取仍需通过 Comment Gate。公开路径可解析但没有已存图 endpoint 的普通评论，实测正文入口仍返回评论未找到。编辑框与提及正文专用入口还要求评论存在正文记录，缺失时返回查找错误。
