# FrontDesk.project/2 资源与正文提取

> [CMS.Mentions](../../article/roadmap/mentions.md)消费有序候选。资源和评论定位统一走 FrontDesk 与 Gate，图不授予额外访问权。

> F0～F1.3 本地实施。F2～F5 按迁移计划接入。

[当前 FrontDesk 合同](../README.md) · [迁移任务 F0–F5](../../../migrations/frontdesk-project-search.md) · [Search 消费方式](../../search/roadmap/search-context.md)

## 调用边界

调用者先取得正确版本且已授权的数据。读取时用 mode 决定准入，用 view 选择读取形状。project 只处理手头的数据，零 SQL、无网络、无写入。它不接受 actor、路径查找或消费者名称，也不能把内部结果变成公开结果。

```text
跨域调用方 -> FrontDesk.article(ref, actor) -> 有权读取的 Article
                                               |
                                               v
跨域调用方 -> FrontDesk.project(source, fields) -> CMS 根 Facade
                                               |
CMS 内部调用方 --------------------------------> CMS.FrontDesk.project
                                               |
                         +---------------------+----------------+
                         v                     v                v
                    资源字段             已生成正文格式      结构字段
                    身份 / 路径           纯文本 / 摘要       Plate 节点
                         +---------------------+----------------+
                                               v
                                    {:ok, requested_fields}
```

根入口按已有 Struct 和明确的正文形状做模式匹配，按字段白名单取值。直接复用 Publisher 已生成的格式，只有结构字段才遍历节点。新增来源先补真实样例与匹配分支，无需资源注册表。CMS 内部不绕回根 FrontDesk。领域内将纯解析叶子与 Capture、Repo、Outbox 分开，避免 Project 与业务流程循环调用。仅公开 project/2，不新增 extract、from_rich 或顶层 Projection。已有稳定读取 view 继续承担精简选列。

```elixir
# 字段合同。fields 始终为非空原子列表，即使只取一个字段也返回 Map。
FrontDesk.project(article, [:title, :locator, :plain_text])
FrontDesk.project(comment.body, [:digest])
FrontDesk.project(body_bag, [:markdown, :toc])
FrontDesk.project(ast, [:mentions, :references, :links])
```

## 输入按实际读取形状识别

| 输入与依据                                                                                                                                                          | 可直接取用                                                                         | 限制                                                                                                                                             |
| ------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------ |
| [Article](../../../../backend/api/lib/groupher_server/cms/model/article.ex) 与[公开详情组装](../../../../backend/api/lib/groupher_server/cms/front_desk/article.ex) | id、thread、snapshot_id、title、subtitle、digest、时间、社区绑定、已加载作者与标签 | title、body、inner_id 等为虚拟字段。identity 和 Lite 不承诺正文，禁止隐式补读                                                                    |
| [Comment](../../../../backend/api/lib/groupher_server/cms/model/comment.ex)                                                                                         | id、thread、article_id、inner_id、已加载作者和 body                                | body 是 has_one。构造评论路径还需要父文章绑定，单凭 article_id 无法推断                                                                          |
| [CommentBody](../../../../backend/api/lib/groupher_server/cms/model/comment_body.ex)                                                                                | json、markdown、html、markdown_toc、plain_text、digest、body_hash、version         | [编辑与提及读取](../../../../backend/api/lib/groupher_server/cms/front_desk/comment.ex)分别只选 json/version、html。不可将局部 Struct 当完整正文 |
| [ArticleBody、ArticlePublicBody、文档 Map](../../../../backend/api/lib/groupher_server/cms/model/article_body_document.ex)                                          | json、markdown、html、markdown_toc、plain_text、thumbnail、schema_version          | 公开详情另补 digest。普通文档没有完整 BodyBag 的 hash 等字段，不强制转 BodyBag                                                                   |
| [BodyBag](../../../../backend/api/lib/groupher_server/cms/artiment/body_bag.ex)                                                                                     | 发布器已生成的格式、toc、digest、body_hash、thumbnail                              | 继续在写入口校验。project 不生成格式、Hash 或伪造缺失字段                                                                                        |
| Plate AST 根列表                                                                                                                                                    | 显式提及、内部引用、链接、正文资产候选                                             | 只做结构分析。拒绝普通列表、裸字符串和不符合合同的 Map，首版列表不表示资源批量                                                                   |

先匹配已知 Struct，再识别无 **struct** 的文档 Map（原子键、json 字符串、schema_version 和约定文档字段），最后校验 AST 节点。禁止任意 Map.take 透传。内部需要 JSON 时复用 [PlateJSON.decode](../../../../backend/api/lib/groupher_server/cms/artiment/plate_json.ex)，它只验证根列表，节点形状和遍历上限需另外检查。沿用 BodyBag 的大小、深度和节点预算。已解码 AST 不再编码。

## 字段合同与失败语义

1. 先按来源白名单校验全部字段，重复字段去重。拒绝外部字符串动态转 atom。返回恰好请求的键，任意一项失败则整体返回已有 ErrorCat 风格的错误，标明字段，不附原始正文。
2. 区分不支持（Comment 请求 title）、未加载（NotLoaded、局部正文缺纯文本）、无效输入（坏 JSON 或节点）和合法空值（已知完整形状且可空的 subtitle）。Ecto 局部 select 可能填入默认值，不能凭键存在推断已加载。对无法区分的字段要求来源提供明确选列信息，否则报不可用。F0 用真实局部选列锁定行为。
3. 资源字段只输出约定摘要，author 不透传完整 User。community_tags 与 article_tags 分开，公开更新时间与业务更新时间分开。toc 从 BodyBag.toc 或持久化 markdown_toc 映射，按已有转换函数与样例对齐。digest 读取来源已有摘要，展示截断归调用方。
4. 只取普通字段或已生成格式时不碰 AST。结构字段共享一次解码，保留节点顺序、重复出现、位置、块 ID、链接种类及原目标信息。为 Capture 提供有序的完整候选集合（建议字段 written_references），不能把按类型拆开的列表拼回去推断原序。候选不代表目标存在、已授权或应发送通知。
5. asset_refs 只描述正文候选和用途。资源状态、社区归属、不可变版本、封面、签名 URL 仍归 Assets 和 Review。结构解析失败不得悄悄变成没有引用。

```text
source + fields
      |
      +--> title / digest / plain_text ----------> 直接取值
      |
      +--> written_references / asset_refs
               |
               +--> 已有 AST 或 decode(json) 一次
               +--> 纯解析器 --> 有位置的候选
                                  |
                    +-------------+-------------+
                    v                           v
               Mentions 解析目标             Assets / Review 核验
```

### MG0 原始证据

[回归样例](../../../../backend/api/test/groupher_server/cms/front_desk_project_test.exs)的 V1 使用零基路径。块 p1 内依次出现 Bob、xx/post/12、Bob、yy/post/36、Doc、评论锚点、Ticket、普通用户 URL。两个 Bob 分别在 [0,0] 和 [0,2]。V2 只保留 p2 的 [0,1]，重新读取保留位置。清空后再建可重用位置。连续实例、首次合法公开及社区归属由下游结合事务事实确认。

written_references 保留完整顺序。mentions 取内联节点，references 取内部候选，links 取链接节点。普通用户 URL 仅进入链接和完整候选。asset_refs 记录正文节点路径与用途，重复图片保留两处。文本和代码中的资产路径仍由审核扫描原始 JSON。

## 身份和读取

[ArticlePath](../../../../backend/api/lib/groupher_server/cms/article_path.ex) 只解析公开路径。稳定身份、访问路径和索引键分别维护。一个 UUID 在不同社区可能拥有不同绑定编号。

```text
Article UUID A ----+--> xx / post / 12 --> 索引投影 A@xx
                   +--> yy / post / 36 --> 索引投影 A@yy
                           |
                           +--> CommentPath = 父路径 + 评论 inner_id
```

沿用领域 identity 和 locator。请求缺少绑定时拒绝生成路径。编辑器、预览和搜索详情经现有 FrontDesk 授权读取，批量按现有上限分组并恢复顺序。资源版本由发布入口选定，不能在 project 内改读最新版本。索引 key、Press URL、通知模板由各消费者自行构造。

[现有读取回归](../../../../backend/api/test/groupher_server/cms/front_desk_test.exs)和[评论精简选列回归](../../../../backend/api/test/groupher_server_web/query/cms/comments/comment_body_sql_test.exs)是迁移基线。具体新增断言与执行批次见[任务表](../../../migrations/frontdesk-project-search.md)。

F1.1 将矩阵和局部选列转成测试，F1.2 实现 project/2 与字段分发，F1.3 验证共享解析和完整返回合同。之后 F3 只迁移 Press。S2.2 直接为新索引提取选定版本的字段，S4.1 验证授权回读和展示，无需改写旧索引投影。

## F1 实施矩阵

下表为目标允许集合。A 为 Article 详情，I 为 Article identity，C 为默认 Comment，D 为完整 Article 正文文档，B 为 BodyBag，J/H 为评论 json/version 或仅 html 的局部读取，T 为已校验 AST。Y 表示可用，Cnd 表示需要下述额外数据，短横表示不提供。

```text
字段                          A    I    C    D    B    J    H    T
identity                     Y    Y    Y    -    -    -    -    -
locator                      Cnd  Cnd  Cnd  -    -    -    -    -
title                        Y    -    -    -    -    -    -    -
subtitle                     Cnd  -    -    -    -    -    -    -
snapshot_id                  Y    -    -    -    -    -    -    -
published_at / updated_at    Y    -    -    -    -    -    -    -
author                       Cnd  -    Cnd  -    -    -    -    -
community / locale           Cnd  Cnd  -    -    -    -    -    -
community_tags / article_tags Cnd -    -    -    -    -    -    -
plain_text / markdown / toc  Y    -    Cnd  Y    Y    -    -    -
html                         Y    -    Cnd  Y    Y    -    Y    -
digest                       Y    -    Cnd  Cnd  Y    -    -    -
thumbnail                    Y    -    -    Y    Y    -    -    -
body_hash                    Cnd  -    Cnd  -    Y    -    -    -
version                      Y    -    Cnd  -    -    Y    -    -
结构候选                      Y    -    Cnd  Y    Y    Y    -    Y
```

- identity 沿用领域 ID 类型，文章包含 thread、UUID，评论包含评论 ID 和父 UUID。locator 沿用 ArticlePath 或带 article 和 inner_id 的评论路径，要求真实绑定。community 仅返回已选的 id、slug；locale 单独取字符串。author 只投影已加载用户的公开 id 和 login；标签按来源分组返回 id、title 列表。时间为 UTC DateTime，snapshot_id 为 UUID，version 为整数。
- 文本和 hash 为字符串，toc 为条目列表，thumbnail 为已生成 Map。D 的 digest 仅在明确附加时可取。完整 CommentBody 采用 C 的正文字段，要求已加载。结构候选包括 written_references、mentions、references、links、asset_refs，均为有序列表，保留各自解析器的节点位置或原始路径证据。
- F0 在读取构造处识别部分选择。J/H 用明确的内部标签和已选字段集合交给投影器，不能让外部参数声明已加载字段。缺乏来源证明的局部 Struct 不开放可能由 Ecto 默认填充的字段。ArticleLite 首版只使用已确认的摘要字段，未列出的形状与字段默认拒绝。测试用同一 ID 分别获取完整与局部结果，验证 nil、默认 version、空字符串和 NotLoaded。
- F1.2 确定发布操作中选定 version 与 body 的所有者。F1.3 在同一操作内对同一版本显式传递不可变分析结果，跨事务重新获取；不跨用户或版本缓存。分别记录单次 project 和整次发布的 decode 次数、耗时与内存，禁止为复用解析而扩大已有选列。
- Review 当前扫描序列化路径，Assets 按结构节点和用途采集。共享解码时保留原始 JSON，分别产生带来源的候选。不得只拿结构图片列表替换审核扫描。用纯文本资产路径、代码块内路径、外链、重复节点、封面和失效资源逐类比较两套结果。审核覆盖及使用关系分别验收。

## F1.1 返回样例与版本边界

以下为目标测试样例，省略夹具构造。文章 version 表示选定文章版本，评论 version 表示该条评论的正文版本，schema_version 表示正文协议版本。三者不可跨资源比较，也不覆盖解绑、撤权等事件，禁止作为索引单调修订号。

```elixir
# 社区绑定编号沿用读取结果，公开路径的字符串编码留给传输层。
assert {:ok, %{
  identity: %{id: ^article_id, thread: :post},
  locator: %{community: "xx", thread: :post, inner_id: 12},
  author: %{id: 7, login: "alex"}
}} = FrontDesk.project(article, [:identity, :locator, :author])

# occurrence.path 为节点位置，normalized_from 为提及来源，保留现有 Parser 证据。
assert {:ok, %{
  written_references: [
    %{internal_mention_candidate?: true, type: :user, value: "alex",
      occurrence: %{block_id: "p1", path: [0, 1], mention_case: :inline_mention,
                    normalized_from: "inline_mention", editor_target_id: "user:alex"}}
  ],
  asset_refs: [%{public_ref: "asset_demo", origin: :node, path: [1]}]
}} = FrontDesk.project(ast, [:written_references, :asset_refs])
```

asset_refs 只承诺节点候选。审核若依赖序列化路径，必须另外保留同版本原始 JSON，由 Review.Media 独立扫描。AST 无法恢复原始转义和路径证据，不可重新编码冒充原件。F4 用“纯文本中有资源路径、无图片节点”的夹具断言两种候选的差异，只有 AST 时不得声明完整审核已通过。
