# Search 查询、保存与分页合同

> 状态：planned

[现行入口](../README.md) · [总体设计](search-context.md) · [执行与索引](execution-and-indexing.md) · [任务 S0.2、S4](../../../migrations/frontdesk-project-search.md)

## 内部表达式

每个 source.filter 解码为 [Helper.QueryBuilder](../../../migrations/query-builder.md) 的纯数据树。Search 负责 JSON 版本、资源与动态能力校验、变量绑定、时间锚点和预算。操作符语义以 QueryBuilder 为准，领域 SQL 编译器和外部引擎用同一组反例验证。普通列表可以直接构造内部树，不依赖 Search。

S0.2 与 Q1 对接使用 `Expression.validate(tree, fields, limits)`。根深度为 1，每层逻辑节点下的子树加一，重复叶子分别计数。Search 在去重前检查 in 成员数，按原始 UTF-8 字节核对文本长度。Q1 在内部树复核 max_depth、max_leaves、max_in_values、max_text_bytes。非法表达式映射为 invalid_filter，超限返回 budget_exceeded，匿名 me 单独返回 identity_required。

[Query](../../../../backend/api/lib/groupher_server/search/query.ex) 限制 JSON 32 KiB、来源 8 个、社区 64 个、排序 4 项。每个分支最多 8 层、32 个叶子、单个 in 32 项。关键词和单个文本值各限 256 字节。排序项使用 `{"field":"relevance","direction":"desc"}`。解码检查形状及预算，执行时再用领域字段表绑定枚举、身份和时间，逐分支验证能力。对象键重复拒绝，集合去重排序，保留逻辑树和分组顺序。

[Ctx](../../../../backend/api/lib/groupher_server/search/ctx.ex) 在入口按[集中配置](../../../../backend/api/config/config.exs)计算单次请求的截止时间，默认 2000 毫秒。若调用方已有更早期限则沿用。每组建议最多 15 条，索引每组最多确认 500 个候选。执行前后及每轮补取检查截止时间，数据库超时由 Repo 配置管理。实际负载预算待 B4 核对。

## 唯一保存形状

每种资源一个分支。下面的编辑器请求查找 xx 社区的文档、更新日志和活跃成员。membership 为拟议字段，只有 Accounts 实际声明后才能使用。

```json
{
  "version": 1,
  "text": "Docker",
  "communities": ["xx"],
  "sources": [
    {
      "resource": "artiment",
      "filter": {
        "and": [
          { "field": "type", "op": "eq", "value": "article" },
          { "field": "thread", "op": "in", "value": ["doc", "changelog"] }
        ]
      }
    },
    {
      "resource": "user",
      "filter": { "field": "membership", "op": "eq", "value": "active" }
    }
  ]
}
```

```text
搜索框 / 筛选器 / 已保存 JSON / AI 工具
                 |
          解码 + 校验版本与形状
                 |
           text + communities
            /             \
    artiment.filter      user.filter
      type, thread        membership
            \             /
         各自授权、排序和限量
```

- version 必填。未知版本、未知键、重复资源、空 sources 均拒绝。一个资源需要多个条件时在该分支用 or。单源也使用 sources，无第二种简写。文本、社区与授权限制对每个适用分支取交集。无社区语义的资源不能静默忽略显式社区条件。
- communities 使用稳定社区引用。示例 xx 表示引用值，若入口传入可变 slug 先解析。省略表示入口默认范围，空数组为零结果。显式访问无权社区不得扩权。查询社区本身用 community 分支。先解析并规范化文本，再校验字段、操作符和类型，最后检查各分支限制。缺省或纯空白 text 视为空串。contains、prefix 的值为空或仅含空白时整单拒绝，即使嵌套在 OR 或 NOT 中也不得省略。无文本时逐个分支校验。每个分支必须有有效限制或明确支持有界浏览。空组合、规范化后无有效谓词的条件、其他分支的限制都不能充当本分支的限制。任一分支不满足则整单拒绝。
- filter 省略表示该分支无附加条件。JSON 组合键为 and、or、not，叶子为 field、op、value（is_null 不带 value）。类型、组合、NULL、时间与转义按 [QueryBuilder 操作符合同](../../../migrations/query-builder.md#通用操作符合同)校验。引用值 {"var":"me"} 仅用于允许的身份字段，匿名返回 identity_required。不得把用户输入直接转 atom、SQL 字段或引擎语法。
- sort 为有序数组，asc/desc。仅 run 接受显式排序。无文本禁止 relevance。有文本默认 relevance 降序，无文本用资源声明的稳定默认顺序。深度、叶子数、文本长度、来源数和执行耗时由入口预算限制，S0.2 固定配置及边界测试。
- 编码使用 UTF-8 JSON，字段和枚举用白名单字符串，时间用 UTC ISO 8601。对象键固定顺序编码，集合值去重排序，保留 sort 顺序和分组展示顺序。测试 decode(encode(q)) 与规范化 q 等价。未知版本明确失败，无旧形状修复。仅保存上述定义，不持久化身份、授权、游标、预算、引擎或已展开的动态值。

## 执行合同

```text
Query + trusted ctx + optional Pagi
          |
    validate source, purpose, bounds
          |
    authorized scope AND text AND (filter tree)
          |
          +-- suggest -> one group per source
          +-- run     -> one source -> one page
```

ctx 由服务端绑定身份、租户、入口用途、允许范围和预算。每次执行重新解析 me、[社区与类型组合](search-context.md#跨社区能力)和首屏 UTC 时间。续页沿用首次时间锚点。用户不能设置用途、候选或权限。text 对每个分支都生效，and/or/not 只组合分支内结构字段。不能用 OR 绕过全文条件或授权。

[领域回调](search-context.md#领域-provider-回调)只接收校验后的单分支。suggest 按来源独立排序、限量、选列，不取总数。run 要求一个来源且支持统一授权和排序。文章与评论共用同一索引顺序时可同页，结构化查询若由两张独立列表执行则先选类型。多来源请求不得静默只取第一组。

## 建议分组

先完成所有分支校验。非法请求、越权资源和不支持的字段整单返回 `{:error, reason}`，不调用任何检索来源。通过校验后按请求顺序返回分组。例如查 Docker 时文章命中、用户来源超时。

```elixir
{:ok, [
  %{resource: :artiment, hits: [article_hit]},
  %{resource: :user, error: :source_unavailable}
]}
```

每组只含 hits 或 error 之一。正常无命中为 `hits: []`。来源不可用返回 `:source_unavailable`，耗尽预算未完成返回 `:budget_exceeded`。其他组仍可使用，不暴露底层错误。

所有来源均执行失败时仍返回分组，前端可统一展示错误。所有来源均无命中时，每组都是 hits: []，展示空态。两种结果都保留请求顺序。

```elixir
{:ok, [
  %{resource: :artiment, error: :source_unavailable},
  %{resource: :user, error: :budget_exceeded}
]}
```

## 分页与排序

可信产品入口确定分页配置，communities 只限定检索范围。全局入口省略社区、选一个或多个社区，或授权后只剩一个社区，均按同一入口配置执行。不会合并社区配置，也不生成跨社区 revision。

| 入口                       | 配置来源                                          |
| -------------------------- | ------------------------------------------------- |
| 社区列表和社区内结构化筛选 | 对应列表的有效配置                                |
| 全局、跨社区直接查询       | 平台默认 Offset，20 条，上限 100，无资源 revision |
| 索引全文查询（含社区内）   | 固定 Cursor，20 条，上限 100，无资源 revision     |
| Monitor 日志查询           | Monitor 入口配置，现行列表固定 Cursor 50          |
| 编辑器、Mention 等 suggest | 分组限量，不使用 Pagi                             |

例如 A 用 Offset、20 条、revision 7，B 用 Cursor、50 条、revision 12。全局全文查询 A+B 和只选 B 都默认按平台页长返回 Cursor。仅修改 B 的列表分页偏好不使全局游标失效，授权范围变化仍须重验。

复用 [Pagi](../../../architecture/pagination.md)。[Search.prepare_pagination/2](../../../../backend/api/lib/groupher_server/search.ex) 接收可信入口和独立分页输入。全局用 :global，全文索引用 :index，列表和日志分别传 {:list, config}、{:monitor, config}。列表无显式配置时传 {:list, nil}。直接路径返回 params 和可选 config，索引路径返回已校验的 Cursor，:suggest 仅接受 nil 并返回 {:ok, :unpaged}。入口选择在范围收缩前完成，授权后仍沿用原入口。Search.run 拒绝外部列表，按实际路径检查分页模式是否可用。显式模式不替换。区分输入解析与最终校验，避免两次补默认值。

```text
Search.run -> check shape and supported mode
              |
              +-- domain -> nil / Offset / Cursor -> Helper.ORM.Pagi.run -> SQL
              |
              +-- index  -> Pagi.validate -> ordered candidates -> CMS
```

- 领域直接查询保留 nil。显式输入用 [Pagi.from_input/2](../../../../backend/api/lib/groupher_server/pagi.ex) 按入口有效页长解析成 Struct，保留调用方的 config_revision。由领域调用 [Helper.ORM.Pagi.run](../../../../backend/api/lib/helper/orm/pagi.ex) 完成最终校验和默认值填充。平台默认时省略 config，显式资源配置时传入同一有效配置。不能在 Search 提前把 nil 转成带 revision 0 的参数再交给无显式配置的 Pagi。
- 索引全文查询使用 Pagi.from_input/2，再调用 Pagi.validate(params, config, false)。config 取平台配置并将 api 设为 :cursor，false 表示没有显式资源配置。候选确认不再分页。
- 遵循[跨 Context 规则](../../../rules/be-context-module-structure.md)，由 GroupherServer.Pagi 根门面委托 [Params.validate/3](../../../../backend/api/lib/groupher_server/pagi/params.ex)。Search 只调用根门面，仍可匹配分页 Struct。
- 两条路径均遵守 revision 规则。显式分页且无资源配置时不得携带 revision。有配置时显式分页需提供匹配的 revision，过期返回 config_mismatch，缺失或配置上下文错误返回 invalid_config_context。
- 索引首屏省略 pagi 时，内部填充的 revision 0 不作为客户端续页参数。下一页用首屏返回的游标作为 after，省略 config_revision。显式传入 config_revision: 0 应返回 invalid_config_context。

| 场景               | 允许行为                                                                                                                  |
| ------------------ | ------------------------------------------------------------------------------------------------------------------------- |
| 领域直接分页       | Pagi.Order 统一生成 SQL 排序和续页条件，唯一键决胜。Offset 必须能返回精确授权总数                                         |
| 索引全文           | 省略分页或显式 Cursor 均走 Cursor，显式 Offset 拒绝。相关性降序、稳定键决胜。允许领域过滤，拒绝只在候选批内按点赞数等重排 |
| 不支持的排序或分页 | 明确拒绝，不擅改模式。索引原始命中数不能作为授权总数                                                                      |

游标绑定规范化查询、授权范围、身份、用途、时间锚点和排序规则。索引游标的签名还覆盖续取位置、排名规则版本和当前 rebuild_id。换身份、范围改变、重建或排名规则变更后拒绝对应旧游标。领域直接分页不依赖索引标识。每次回读仍要鉴权。补取和预算规则见[候选分页](execution-and-indexing.md#候选分页)。

## 排名与统计回读

**产品决策 A，2026-12-26 已确认。** 首版全文按相关性降序、稳定键决胜。点赞、评论和回复数量只用于实时展示及已声明的领域过滤。热门列表走领域 SQL，票数过滤用 QueryBuilder 与当前 Stats。全文热度排序整单拒绝，禁止当前页重排。旧刷新和排名依赖保留至 B4 同负载对照通过且 S4.2、E6.5、E7.3 完成对应索引的联合切换。

CMS 按类型与 Binding 批量确认候选、Gate 及当前版本，按选集批量读取公开统计，保留 StatsPublicationFence。私人状态仅按当前身份从 Fact 读取。按原顺序过滤并有界补取，禁止逐项调用 [ArticleStats](../../../../backend/api/lib/groupher_server/cms/article_stats.ex) 的单资源读取。用 1、10、50、100 条候选和 0%、50%、90% 无效比例，交叉高低选择性、双绑定、前 100 条无效，比较 run 与 suggest 的 SQL 指纹、返回行数、补取批次、连接等待和 p95。按读多写少、写多读少和混合负载核对 B4 净成本，按实际合批交付量核算。

票数条件 `upvotes` 仅用于声明支持的 Article，允许整数 eq、gt、gte、lt、lte。未证明 Comment 票数或混合类型范围时拒绝。CMS 在授权和版本确认后按文章批量读取已发布的 article/upvote/fixed 统计。同一文章的票数可供多个合法绑定复用，结果键和定位仍按绑定区分。

就绪判定沿用 `ArticleStats.search_counts/2`。缺 ReactionStats 时，只有 ArticleStats 存在且无 fence，或 ArticleStats 存在且 fence 正常、latest_revision 为 0，才可表示零票。缺 ArticleStats、repair_required 或正 revision 缺 ReactionStats 时先判未就绪，禁止把缺证当零、NULL 或 false 再经 OR、NOT 命中。run 返回 source_unavailable，suggest 仅该组报错，M1 返回 not_ready 和可复核凭据。直接 SQL 须区分缺证与真实失配，不能丢掉缺证行后声称精确总数。

S3.4 和 S4.1 对照 9、10、11 票的阈值、合法零票和缺证反例。候选 A/B/C/D 分别为 11/9/30/10 票，gte 10 且页长 2 时先交付 A、C，再交付 D。撤权和统计变化后重验并按原序补取。M1 另验正文未变而票数跨阈值，缺少连续性或变化来源时禁止开放订阅。

## 单资源匹配

M1 同时提供受控的 `Search.match(resource_ref, query, ctx)` 和 `Search.batch_match(resource_ref, queries, ctx)`。后者对一个资源版本有界批量评估多条条件。输入携带独立候选键及可信收件人上下文，结果按键完整返回下表六种结果，单项错误可隔离。禁止用批次位置关联或用统一后台身份代替订阅者。

M1 验证匹配合同，Subs S4 按资源和字段判断能否启用。每个条件都须有可靠的变化来源、实际输入凭据、当前授权和同键等价验证。

内部调用 `Search.match_field_status({:article, :post}, "tag")` 读取 CMS 的显式状态。只有 `{:ok, :available}` 允许进一步校验条件。已知但未准入的字段返回 `:not_admitted`，未知资源或缺失声明返回 `:unknown`，暂时缺少执行能力返回 `:temporarily_unavailable`。只有显式 `:retired` 能作为永久下线证据，当前没有此类记录。缺失名单不能终止旧条件。字段状态只说明当前能力，连续性与交付前复核仍由 Subs 核验。

当前 [Post 直接匹配用例](../../../../backend/api/test/groupher_server/search/match_direct_test.exs)核对公开选版及原绑定。每批 1～32 条，按收件人和 UTC 锚点分组，组内一次读取。同一资源的反序输入按候选键等价，失权的收件人只得到 inaccessible。直接匹配仅接受 type、thread、state、title、tag，拒绝票数、时间及全文条件。标签和状态变化分别回读，选版相同也重新计算。字段能否用于订阅还须由 Subs 核验其变化来源和连续性。

| 路径                             | 允许真实订阅的额外条件                                                                                                                                       |
| -------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| 直接读取正式内容或权威结构化字段 | 可独立核验当前版本和计算结果，不依赖新索引上线                                                                                                               |
| 依赖索引或 Provider 特有语义     | 对应索引已按 [S4.2](../../../migrations/interaction-search-eventhub.md#search-联合切换) 正式接管，实测增量、撤回和停消费后追平。夹具通过或一次重建成功都不够 |

组合条件逐项满足，未开放字段使整条规则不可创建。已上线后短时落后按下表返回未就绪，禁止静默丢弃条件或改用语义不同的匹配路径。

优先用同一规范化检索文档直接匹配，每批同版本正文尽量只加载和规范化一次。只有字段、分词、过滤、授权、me、时间锚点等价才共享对应计算。以同键检索验证等价，依赖 Provider 特有语义时走索引就绪路径或拒绝开放。不能从索引缺行推断未命中。命中和失配都返回本次实际核验的输入凭据 evidence，Subs 将其作为 match_evidence 的匹配部分。允许一批共用资源凭据，按候选键绑定各自的条件、授权上下文和时间锚点。凭据仅在内部流转，不复制正文或订阅词。

CMS 等资源所属领域提供发生身份、当前范围和正文、标签、状态等相关输入版本。Search 证明使用了哪些输入及计算结果，索引路径还要证明索引就绪。正文版本或索引修订单独都不足以证明结构化字段未变。Gate 及关系所属领域确认准入。Subs 用凭据[复核 Match](../../subs/roadmap/matching.md#已有-match-的复核)，独立决定是否沿用原触发。缺少连续等价证明时不得仅凭首尾摘要相同推断连续，不建逐规则版本链。

资源引用含类型、业务 ID、社区、必要 Binding 和目标公开版本。服务端限定订阅用途、单社区、订阅者身份和预算。复用 Query、QueryBuilder、Provider 与领域确认，拒绝越权范围和不支持的字段。无分页、排序和列表扫描。相同条件下应与把检索限定到该键的结果一致。

| 返回                              | 调用方处理                                                                                            |
| --------------------------------- | ----------------------------------------------------------------------------------------------------- |
| `{:ok, {:matched, evidence}}`     | Subs 复核版本和规则，按真实发生身份裁决首次命中                                                       |
| `{:ok, {:not_matched, evidence}}` | 新候选结束本次判断。已有 Match 由 Subs 确认当前失配，Messaging 暂停该依据的未完成投递，保留可恢复身份 |
| `{:ok, {:not_ready, evidence}}`   | 保留工作，按版本就绪信号或有界退避恢复                                                                |
| `{:ok, {:superseded, evidence}}`  | 提供权威替代依据，按已选策略处理旧版本                                                                |
| `{:ok, :inaccessible}`            | 本次不披露目标存在性。Subs 另向权威方核实可恢复性，不能据此认定永久撤回                               |
| `{:error, reason}`                | 超时和执行错误按分类重试或隔离，保留诊断                                                              |

按[权限生效与派生数据](../../../migrations/interaction-search-eventhub.md#权限生效与派生数据)处理失权，me 固定为订阅者。时间条件以触发时的 UTC 锚点计算，重试沿用同一值，每次重验当前权限。仅靠时间推移才成立的条件需领域提供触发事件，否则不开放。内容版本、索引修订、领取与请求代次、rebuild_id 各自独立。重建只恢复原等待任务，不生成业务发生身份。当前有效内容策略和等待退出见 [Subs 首次命中顺序](../../subs/roadmap/matching.md#首次命中顺序)。

### 匹配语义变化

匹配凭据带 `matching_semantics_version`，仅在分词、归一化、过滤或 Provider 行为可能改变匹配真值时更新。部署、排名调整和 rebuild_id 不代替语义标识。切换本身不产生业务触发、不扫描历史。新业务变化按当前语义判断，尚未完成的 Match 在下一次必要复核时使用当前语义和原时间锚点，保留原事实与防重身份。已证实失配者须先由 Subs 确认[未覆盖的合格业务变化](../../subs/roadmap/matching.md#新候选与旧资格恢复)，不能因新语义或迟到旧事件重新排期。字段永久下线时由 Subs 停用依赖该字段的已保存条件，终止旧未结资格，提示本人管理。不得删谓词扩大范围或无限等待。临时索引落后仍按未就绪处理。

权限读取异常返回错误。确认不可访问时，由资源和关系所属领域提供必要的内部依据，Subs 决定等待恢复或终止。保持六类返回结果，不向外部调用者公开受限目标的原因。
