# QueryBuilder 通用查询表达式与 Ecto 构造工具

> Q0 基线和 Q1 纯表达式已合入。Q2 已合入 #686，Q3 和 Q4 已合入 #692。Q5 对照和合并基线复验见本页末尾。

[总实施顺序](frontdesk-project-search.md) · [Search 资源分支与序列化](../feature/search/roadmap/query-contract.md) · [领域边界](../rules/be-context-module-structure.md) · [Pagi 合同](../architecture/pagination.md)

本页是 Q0–Q5 的任务和验收记录入口。可以与 FrontDesk 的 F0–F5 独立推进。Q1 交付表达式语义，Q2 交付 SQL 构造后即可接入领域查询。无需等待索引、Registry 或外部引擎。现有代码见 [Helper.QueryBuilder](../../backend/api/lib/helper/query_builder.ex) 和 [CMS.QueryBuilder](../../backend/api/lib/groupher_server/cms/query_builder.ex)。

## 依赖方向

```text
Search.Query (版本、资源分支、text、sort)
    |  解码 JSON / 校验当前能力 / 绑定 me 与 UTC now
    v
每个分支的 Expression <----- 普通列表或 Monitor 也可直接构造
    |                                      |
    +--> 引擎适配器编译自身语法             +--> 领域字段白名单、关联、授权
                                               |
                                         Helper.QueryBuilder
                                               |
                                          Ecto.Query
                                               |
                                    领域 Repo 执行 + Pagi
```

只提取 Groupher 多处重复的语义，例如 UTC 窗口、字面量转义、授权范围内的逻辑组合。简单 where、order_by、limit 直接使用 Ecto。以 helper/query_builder.ex 为入口，按实际复用拆文件，不预设每类操作一个模块。

Expression 不能依赖 Ecto、Search 或领域 Schema。其余构造工具可以使用 Ecto，不执行 Repo、不解析权限、不反向调用 Registry。领域在自己的查询中映射字段、命名 binding、关联与聚合；全文检索和相关性由搜索实现负责。limit 不等于分页，游标、PageInfo 和请求上限归 Pagi。

## 基线与合并判断

| 现有入口                                                                                                                                                       | 处理策略                                                                                                  | 首要反例                                                       |
| -------------------------------------------------------------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------- | -------------------------------------------------------------- |
| [Helper.filter_pack](../../backend/api/lib/helper/query_builder.ex)                                                                                            | 检查 sort、when、first 的真实重复逻辑，先列出所有调用方；现有函数忽略未知键，不可直接编译 Search 请求     | 拼错字段使结果扩大                                             |
| [贡献统计](../../backend/api/lib/groupher_server/analysis/contribution/query.ex)                                                                               | recent_inserted 按 UTC 自然日计算，保留该业务含义。滚动窗口独立建模                                       | 正午向前 24 小时与从昨天零点开始不同                           |
| [CMS.QueryBuilder](../../backend/api/lib/groupher_server/cms/query_builder.ex)                                                                                 | 保留 CMS 枚举、状态、标签和社区关系；两个 load_inner_users 只考虑合并相同的 join/select，后续过滤各自决定 | upvotes、views 当前分支原样返回，追踪最终 SQL 后决定实现或拒绝 |
| [文章分页](../../backend/api/lib/groupher_server/cms/articles/pagination.ex)                                                                                   | 对照标签 join + distinct/group_by 与当前 binding 下的 exists。先锁定领域语义，再决定同类入口是否统一      | 同一文章仅在另一社区有标签，不得命中当前绑定                   |
| [用户选择](../../backend/api/lib/groupher_server/accounts/search/user.ex)和[社区管理员](../../backend/api/lib/groupher_server/cms/communities/admins/query.ex) | 复用 login、nickname 的字面量匹配。权限范围、用户字段、上限和排序留在各入口                               | 输入 % 或 _ 不应匹配整张表                                     |
| [Accounts Dataloader](../../backend/api/lib/groupher_server/accounts/query/dataloader.ex)和[ORM](../../backend/api/lib/helper/orm.ex)                          | 检查过滤发生在关联前还是后，保留正确根 binding                                                            | 插入 join 后错误过滤目标用户或社区                             |

## 表达式与编译

以下为内部树形状。外部 JSON 只由 Search 定义，资源名、字段名和操作符经过白名单映射。普通列表调用方可以直接构造同一棵树，不需要 Search.Ctx。

```elixir
{:and, [
  {:or, [{:eq, :status, :open}, {:gte, :upvotes, 10}]},
  {:not, {:is_null, :published_at}},
  {:within, :published_at, "7d"}
]}
```

```text
可信基础查询 + 授权约束
             AND
     (status = open OR upvotes >= 10)
             AND
     published_at IS NOT NULL
             AND
     start <= published_at < now
```

## 通用操作符合同

QueryBuilder 定义纯表达式的语义。Q1 的测试直接构造内部树，无需 Search 的 JSON 解码器、变量或身份。

| 节点或类型     | 允许形式与语义                                                                                                        |
| -------------- | --------------------------------------------------------------------------------------------------------------------- |
| 组合           | and、or 接受非空子树列表，not 只接受一个节点。集合补集限于授权范围                                                    |
| 枚举、引用     | eq 比较同型值，in 接受非空同型集合                                                                                    |
| 数值、UTC 时间 | eq、gt、gte、lt、lte 使用同型标量；时间另支持 within，正整数加 m/h/d 分别表示分钟、小时、天，区间为 [now 减时长, now) |
| 文本           | contains、prefix 按字面量匹配，转义规则见下；全文短语交给声明支持的检索引擎                                           |
| 布尔与空值     | 布尔仅 eq；可空字段支持无值的 is_null。其他比较对 NULL 为假，逻辑树采用二值求值                                       |

1. 领域提供字段类型、允许操作和到 binding 的映射。按上表校验整棵树；拒绝空组合、类型混用、非法时间、未知键、深度和子句超限。返回 tagged tuple，不允许失败后返回未筛选的查询。
2. 表达式不能包含任意 SQL、Ecto 字段、匿名函数或未解析外部标识。编译时才将叶子映射到领域字段或领域提供的关联谓词，值使用参数绑定。按树组合 dynamic，最后与授权范围做 AND。禁止把 OR 直接追加为作用于整条授权查询的 or_where。含关联的 OR/NOT 还要覆盖无关联行，避免提前 inner join 丢行。
3. is_null 单独处理，其他比较遇 NULL 计算为 false 后再做 NOT。时间使用一次捕获的 UTC now。自然日窗口取当日零点到次日零点前；滚动窗口取 now 减时长到 now 前。现有闭区间改写前验证边界精度。文本先转义转义符本身，再处理 % 和 _，由构造工具添加模式通配符。普通列表按用途处理空词。[Search](../feature/search/roadmap/query-contract.md) 在编译前拒绝空或纯空白的 contains、prefix，禁止删除叶子后放宽条件。

### Q1 纯合同

[Expression](../../backend/api/lib/helper/query_builder/expression.ex) 只校验内部数据。调用示例见[独立测试](../../backend/api/test/helper/query_builder/expression_test.exs)。

```elixir
fields = %{
  upvotes: %{type: :integer, ops: [:eq, :gt, :gte, :lt, :lte], nullable: false}
}

limits = %{max_depth: 4, max_leaves: 4, max_in_values: 3, max_text_bytes: 16}
tree = {:and, [{:gte, :upvotes, 10}, {:lt, :upvotes, 20}]}
{:ok, ^tree} = Helper.QueryBuilder.Expression.validate(tree, fields, limits)
```

- 字段表按资源分支提供，枚举增加 values，引用增加 value_type，支持正整数与非空 UTF-8 字符串。数字区分 integer 和 float，时间使用 UTC DateTime。整数限 PostgreSQL bigint 的有符号 64 位范围，整数引用另要求正值。文本与字符串引用拒绝嵌入 U+0000。超界或含 NUL 的叶子在构造 SQL 前使整树返回 invalid_value。叶子必须同时符合类型允许的操作和字段 ops。is_null 另要求 nullable，禁止带值。within 接受正整数及 m/h/d，拒绝超出日历范围的时长。validate 保留原始时长，编译阶段按调用方传入的 UTC 锚点展开。
- 四个预算值由调用方提供，示例只用于测试。根深度为 1，组合、not 各增加一层。重复叶子逐个计数。in 按去重前成员数限量，单文本按原始 UTF-8 字节计量。空串和纯空白文本拒绝，普通列表的空词策略由入口决定。非法条件整树失败。
- 错误原因为 invalid_shape、unknown_field、unsupported_operation、invalid_type、invalid_value、invalid_limits、budget_exceeded。Search 将前五种映射为 invalid_filter，超限映射为 budget_exceeded。invalid_limits 表示调用方配置错误。匿名 me 在 Search 解析时返回 identity_required。
- Search.Query 先处理外部版本、规范化、能力、资源字段映射和变量，再按分支校验内部树。Search.Ctx 持有授权、身份、用途、预算和 UTC 锚点。省略 filter 时跳过校验，不能把非法树转换为空过滤。原始输入在规范化前也要检查预算。续页和复核沿用首屏锚点。
- v1 的 upvotes 只在声明支持的 Article 分支提供。Q2 负责比较构造。领域按授权绑定批量读取 ArticleStats、article/upvote/fixed ReactionStats 和相同维度的 StatsPublicationFence，沿用 search_counts/2 的零票语义。统计修复中、缺 ArticleStats 或正 revision 缺 ReactionStats 不能用零或 NULL 替代。先排除无权目标，再确认统计可用性，最后求值。缺证时 run 返回 source_unavailable，suggest 仅该组报错，M1 保留 not_ready 和复核依据。
- 票数过滤按原候选顺序，9、10、11 票使用 gte 10 时只保留后两项。双绑定独立鉴权。9/10/11、零票、缺证和跨绑定已在 Q2 对照，补取仍待 Search 联验。全文按相关性与稳定键排序，热门列表走 SQL。现役排序和刷新路径保留至联合切换。

## 排序所有权

```text
校验排序字段、方向、NULL 位置和唯一决胜键
      +--> 非分页 -> Ecto.order_by
      +--> Pagi   -> 构造 Order descriptor -> Pagi 唯一设置 ORDER BY
```

[Pagi 合同](../architecture/pagination.md)要求输入查询没有预置排序。分页路径可复用过滤、时间和文本谓词，禁止把带 sort 或 first 的 filter_pack 直接串到 Pagi 前。相关性分数由调用方生成，排序与续页比较必须使用同一 descriptor，包含分数方向、NULL 顺序与唯一键。普通查询可直接用 Ecto 排序。

## 实施与完成条件

```text
Q0 调用基线 -> Q1 纯表达式 -> Q2 Ecto 构造
                                  +--> Q3 CMS --------+
                                  +--> Q4 Accounts ---+--> Q5 对照验收
```

- [x] **Q0，无前置。** 根目录运行下列清单，追踪别名、根 Facade、委托、导入和测试。逐入口记录支持字段、默认值、未知条件、排序、limit、权限来源、SQL、返回 ID 顺序和总数，分类为复用、增强、领域保留或无调用。核实 domain_query/2 是否存在真实调用。先报告，不设硬门槛。
- [x] **Q1，依赖 Q0。** 区分分页排序描述与非分页 SQL 输出，实现 Expression 与类型校验，建立表驱动测试。覆盖嵌套逻辑、同字段多次出现、非法枚举、NULL、未知操作、预算边界和跨字段类型。独立执行不需要数据库，失败请求不能进入编译。
- [x] **Q2，依赖 Q1。** 根据 Q0 的重复点实现过滤、时间和文本构造，交付支持的操作矩阵。断言 Pagi 输入无预置 order_by 或 limit，普通列表可独立排序。新增 test/helper/query_builder/ 下的纯函数及 PG 测试。固定 UTC 正午、月末、闰日和相同时间戳；验证绑定参数、授权外同名行、空关联、LIKE 特殊字符与两页无重漏。用参考求值结果对照实际 PG 返回的 ID。
- [x] **Q3，依赖 Q2。** 先锁定双社区、多标签、无标签、分类和状态的期望，核对当前 binding、任意或全部命中及分页计数，再合并等价子句。逐个确认 upvotes/views 是否由其他位置排序。缺失支持时明确拒绝，不能静默放行。保留独立的领域查询，删除确认无调用的空钩子。
- [x] **Q4，依赖 Q2。** 接入 Accounts 用户选择和 CMS 管理员的共同文本匹配，回归 Dataloader 及贡献窗口。验证中文和英文中段、前缀、空词、特殊字符、同名排序、用户选择上限 15 与管理员权限。若与 Q3 共改 CMS 文件按函数交接。
- [x] **Q5，依赖 Q3、Q4。** 检查分页 SQL 的排序只来自 descriptor，覆盖同分、NULL、翻页和反向读取。用 Q0 同夹具对照 ID、顺序、总数、SQL 次数、行数、耗时与执行计划。明确记录批准的行为变化及原因。回归时撤回受影响的调用方迁移并保留失败夹具；不新增旧语法适配或双执行分支。确认无遗漏调用方后删除重复路径并更新操作矩阵。

## Q0 · 调用与 SQL 基线

基线 `4481ae5a5`，独立 secondary 测试库 910 项迁移。按本文清单核对 lib、test、dev、priv 的名称、导入、委托和调用，检查额外 ILIKE 入口。已执行下文四个现有测试文件，共 38 项通过。[新增基线](../../backend/api/test/helper/query_builder/baseline_test.exs) 14 项通过，采样命令为 `MEH03_Q0_REPORT=1 MIX_ENV=test mix test test/helper/query_builder/baseline_test.exs --seed 621213 --max-cases 1`。本批只增加证据，不接管现役查询。

### 调用归属与行为差异

- **通用构造。** Helper.filter_pack 按根 binding 添加 active_at、inserted_at、index 的升降序，today、this_week、this_month、this_year 的 inserted_at 自然日闭区间和 first limit。未知条件忽略，缺省无额外排序或上限。复用 UTC 与字面量语义，Q1 严格树独立校验。两个 load_inner_users 均以第二个位置取关联 user，未见外部调用。CMS.domain_query/2 只有定义和 spec。Q3 再核实删除范围。
- **CMS 领域保留。** CMS.QueryBuilder.filter_pack 先处理 order，再经 Helper，最后处理 length、四种标签、cat、status、thread、category 与社区关联。单标签 nil/空串跳过，复数标签用 in。旧标签 join 按 article.id 去重，未关联当前 binding。非法枚举可能走 id == -1，非法 thread 为 false。现役页查询先走领域校验，禁止把宽松 pack 当作通用外部编译器。
- **文章。** CMS.page_articles 经 Articles.Pagination 校验、模块启用和可见 binding 范围。author_id、community、community_tag(s)、when、cat 各自处理，只有 when 进入 Helper。order 与 sort 互斥，拒绝分页键、未知键、非法枚举与单双标签并用。默认 active_at 降序，Doc 使用 doc_active_at。upvotes、views、comments 走 ArticleLite 关联，publish 按 published_at。旧 helper 的 upvotes/views 空分支不影响这条路径。保留领域过滤和 Pagi 唯一排序。
- **社区与评论。** CMS.page_communities 先去 nil，公共 Gate 后只传 category 给 CMS pack。默认 inserted_at/id 降序，也支持 views 排序。CMS.page_published_comments 只接受 sort，作者与父绑定共同约束可见性。去 sort 后 pack 为空，默认 inserted_at/id 升序，显式 desc_inserted 降序。两者直接返回 Page.Offset，缺配置时显式 revision 0 以 invalid_config_context 拒绝。文章返回 page_info。Q3 评估空调用，分页入口继续使用原合同。
- **标签组与推荐。** CMS.list_community_tag_groups 把 community 映射为 community_slug，组和预加载标签均按 index/id 升序。函数本身不设上限或 Gate。Accounts.list_default_community_suggestions 经 CMS 根 query_builder_filter_pack 筛公开 pl 分类，排除 home，distinct 后按 inserted_at/id 降序最多 20 条，另查 Home 并追加。保留分段查询和领域授权。
- **选择器。** GraphQL search_users 经 Accounts.search_users，admin_candidates 经 CMS.search_community_admin_candidates。前者公开，后者要求登录、社区解析和 admin.invite，排除本社区成员与 pending 请求。两者按 login/nickname 中段 ILIKE，id 降序最多 15。空串与通配符仍生效，Q4 字面量转义属于行为变化。另有 CMS.Search.Community 的公开 title/slug/aka 匹配与分类、资产标题/文件名匹配、Activity 主体标题匹配，分别保留原范围。
- **订阅。** Accounts.dataloader_source 仅对 communities_subscribers 与 filter 组合使用 pack，先过滤订阅行再 join 取社区。直接回调按订阅时间而非社区时间排序。Dataloader 批次为两个社区发出一次 lateral SQL，每个父键单独 limit，实际返回 Community。该回调无独立 Gate，调用方负责范围。
- **贡献。** Analysis.list_contributions_digest 的用户范围为 user_id 和 date 不晚于今日，再按 inserted_at 取最近 6 个自然月。社区记录按 community_id 和最近 30 天，摘要为 31 个日期槽。缓存命中不访问 Repo。两类 SQL 均无排序和 limit，不能替换为滚动小时窗口。
- **测试专用。** ORM.find_all/2 在四个评论表情测试里传入 comment_id 和 user_id。实测 SQL 无 WHERE，目标用户之外的另一名用户也返回。现有用例未隔离该差异。需单独校正测试查询，不能把旧 pack 泛化为任意字段过滤。

### 漏过滤与订阅加载的可达性

- **ORM.find_all/2。** 生产 lib、dev 和 priv 未发现调用、导入或委托。除本批反例外，仅 `test/groupher_server/cms/comments/emotion/` 的 `doc_comment_emotions_test.exs:287`、`blog_comment_emotions_test.exs:287`、`changelog_comment_emotions_test.exs:287`、`post_comment_emotions_test.exs:308` 调用，均在同一用户两种表情的测试里。实际执行 `SELECT … FROM "cms"."comments_users_emotions" AS c0`，无 WHERE。夹具为同一评论两名用户各一条 heart，指定其一仍返回两条。随后同一组条件的 ORM.find_by 只命中目标。现有断言可能混入其他用户或评论，当前没有生产披露证据。
- **目标语义。** 这四处需要 `comment_id == 指定评论 AND user_id == 指定用户`，返回全部匹配表情，空集为 []，无隐式 limit。应在受控测试中以显式 Ecto 条件取代误用。最早可在 Q0 后单独修正四个测试，旧 helper 清理随 Q3 核验。不得以漏过滤作为 Q2 等价条件、授权或分页基线。
- **Loader 键。** Schema 注册 Accounts 源，调用 `Dataloader.load(loader, :accounts, {:subscribers, %{filter: %{sort: :desc_inserted, first: 1}}}, community)` 时，Community.subscribers 关联声明为 `{"communities_subscribers", CommunitySubscriber}`，期望 CommunitySubscriber。真实批次对两个父社区发出一条 lateral SQL，按订阅时间各取一行，却返回两个 Community，确认该直接调用错型。当前 GraphQL 的 Accounts loader 只用于 social、achievement 等字段，未发现该订阅键的线上调用。
- **生产入口。** `subscribed_communities` 经 Profiles resolver → Accounts.page_subscribed_communities → Profiles.List，按订阅者 ID 子查询、公开社区 Gate 和社区自身 inserted_at/id 排序。反向时间夹具中，生产降序为社区 2、1，回调按订阅时间先取社区 1。社区 2 暂停后生产仅返回社区 1，裸回调仍能读到 2。`paged_community_subscribers` 经 CMS.page_community_members → Communities.Subscribers.Query，按社区 ID 子查询取 User，实测返回订阅人。该分支依赖上游社区解析，不能将裸回调的结果当作授权证据。未发现现役订阅入口经此 loader 越权或错返。最早 Q4 按实际调用核验后清理未使用的特殊分支，保留现役两条分页路径。

### 采样结果

以下为单次观察，非性能预算。每次从调用入口计时，排除建夹具和核对结果。Repo 事件按调用进程及关联任务记录，行数含计数、预加载、授权和置顶。报告模式输出 SQL 模板、参数类型与业务 ID，不输出绑定值。相同社区连续调用可复用配置，冷暖次数分别保留。文章编号按夹具创建顺序表示，其他 ID 按局部夹具定义。

| 样例                | 结果顺序及总数               | SQL 次数 | 每句返回行数              | 耗时 µs | 最慢 SQL µs |
| ------------------- | ---------------------------- | -------: | ------------------------- | ------: | ----------: |
| 标签组              | 1 组、2 标签                 |        4 | 1、2、1、1                |    2811 |         216 |
| 评论显式 revision 0 | 拒绝                         |        0 | —                         |    7857 |           0 |
| 评论默认            | 1、2 / 2                     |        7 | 1、2、2、1、1、1、1       |  102249 |       39875 |
| 评论降序            | 2、1 / 2                     |        7 | 1、2、2、1、1、1、1       |   79322 |       40829 |
| 父文章限制后        | 空 / 0                       |        3 | 1、0、0                   |   61987 |       32947 |
| X 查 Y 标签         | 空 / 0                       |        7 | 1、1、1、1、1、0、0       |   35464 |       10332 |
| Y 查同标签          | 共享文章 / 1                 |        8 | 1、1、1、1、1、1、0、0    |   22707 |        9142 |
| X 两标签            | 本地文章 / 1                 |        7 | 1、1、1、1、1、0、0       |   21215 |        8778 |
| X 混合标签          | 本地文章 / 1                 |        7 | 1、1、1、1、1、0、0       |   20277 |        8572 |
| 通用排序和今日      | 1 条                         |        1 | 1                         |     557 |         211 |
| 置顶与今日          | 2、1 / 2，另置顶 1 条        |        9 | 1、1、1、1、1、2、0、1、0 |   20745 |        8124 |
| 游标首屏            | 2，另置顶 1 条               |        7 | 1、1、1、2、0、1、0       |   22663 |        9613 |
| 游标续屏            | 1，无置顶                    |        5 | 1、1、1、1、0             |   12372 |        7873 |
| 用户选择            | 同名 18 人取 ID 降序前 15    |        1 | 15                        |    2049 |         223 |
| 管理员选择          | 排除 2 人，剩余 16 人取前 15 |        6 | 1、1、1、0、1、15         |    4417 |         312 |
| 无权邀请            | 拒绝，无候选读取             |        5 | 1、1、1、0、0             |    1022 |         222 |
| Dataloader 两个父键 | 每个社区 1 条                |        1 | 2                         |    8343 |        1056 |
| 用户匹配 qzero甲%乙 | 3 人，ID 降序                |        1 | 3                         |     723 |         679 |
| 用户匹配 qzero甲_乙 | 2 人，ID 降序                |        1 | 2                         |     209 |         179 |
| 用户匹配 甲X        | 2 人，ID 降序                |        1 | 2                         |     262 |         203 |
| 用户空词            | 3 人，ID 降序                |        1 | 3                         |     245 |         215 |
| 表情 find_all       | 目标用户及另一用户           |        1 | 2                         |     411 |         220 |
| 用户贡献            | 1 条，合计 2                 |        1 | 1                         |    2898 |         194 |
| 社区记录            | 1 条，计数 3                 |        1 | 1                         |     343 |         168 |
| 社区摘要            | 31 天，末日 3                |        1 | 1                         |     245 |         171 |
| 缓存命中            | 与上次相同                   |        0 | —                         |       3 |           0 |
| 点赞排序            | 1、3、2 / 3                  |        8 | 1、1、1、1、1、3、0、0    |   21216 |        8179 |
| 点赞第 1 页         | 1、3 / 3                     |        7 | 1、1、1、1、2、0、0       |   52297 |       27653 |
| 点赞第 2 页         | 2 / 3                        |        6 | 1、1、1、1、1、0          |   13611 |        8248 |
| 浏览排序            | 2、3、1 / 3                  |        7 | 1、1、1、1、3、0、0       |   18417 |        7733 |
| 浏览第 1 页         | 2、3 / 3                     |        7 | 1、1、1、1、2、0、0       |   18181 |        8275 |
| 浏览第 2 页         | 1 / 3                        |        6 | 1、1、1、1、1、0          |   13282 |        8023 |
| 审核限制后          | 3、2 / 2                     |        7 | 1、1、1、1、2、0、0       |   14237 |        7953 |
| 已订阅社区          | 2、1 / 2                     |        2 | 1、2                      |    6316 |         780 |
| 社区订阅人          | 1 名 User / 1                |        2 | 1、1                      |    2341 |         211 |
| 暂停社区后          | 1 / 1                        |        2 | 1、1                      |    1059 |         644 |
| 订阅降序            | 社区 1                       |        1 | 1                         |     428 |         196 |
| 订阅升序            | 社区 2                       |        1 | 1                         |     396 |         194 |
| 社区显式 revision 0 | 拒绝                         |        0 | —                         |     851 |           0 |
| 社区分类            | 2、1 / 2                     |        2 | 1、2                      |    2967 |         404 |
| 公开社区选择        | 1                            |        1 | 1                         |    2483 |         522 |
| 默认推荐            | 2、1，无 Home                |        2 | 2、0                      |    1193 |         413 |

非法 order、sort/order 并用、first、status、非法 cat、when=7d 和单双标签并用均拒绝，零 SQL。标签页及计数查询均使用当前 binding 的 exists，count(DISTINCT binding.id) 排除置顶。点赞排序实际为 coalesce(reaction.count, 0) DESC NULLS LAST 加 binding.id DESC，浏览同理取 stats.views。游标不执行总数查询。用户匹配中 % 命中 3 人、_ 命中 2 人，旧空串返回全部 3 人。管理员查询包含两个本社区排除子查询，另一社区 pending 不影响当前候选。

独立库 pg_indexes 核对 article_binding_tags 的 (article_binding_id, tag_id) 主键、article_bindings 的 (article_id, community_id) 唯一键、article_stats 的 (thread, article_id) 唯一键和 views/comments_count 排序索引。interaction_reaction_stats 具备 article_id/type/emotion 唯一索引及 type/emotion/count/article_id 排序索引，均限 article_id 非空。社区申请具备 pending 的 community_id/subject_user_id 部分唯一索引，订阅具备 user_id/community_id 唯一索引和各自单列索引。索引存在不代表实际命中，Q5 在等价数据规模下核对执行计划。

**Q1 放行。** 当前基线允许独立实现纯表达式和预算校验。现役排序、权限和旧通配符行为留待 Q2～Q5 分批验收。Q0 未改生产调用，未验证生产负载、全量反向翻页或索引切换。

## Q1 · 验证与交接

Q0 基线提交为 `d82f91634`。Q1 仅交付纯校验和独立真值反例，未修改领域入口、排序、Pagi 或 Search。纯测试可用以下命令独立执行，未启动应用或测试数据库。

```bash
elixir -r lib/helper/query_builder/expression.ex -e 'ExUnit.start(); Code.require_file("test/helper/query_builder/expression_test.exs")'
```

Q0 中 ORM.find_all 和订阅 loader 的异常只作历史反例。修复时将对应断言改为目标过滤和正确类型，保留旧结果记录。不得把误过滤或错类型作为后续等价条件。

## Q2 · SQL 编译与交接

[SQL.filter/5](../../backend/api/lib/helper/query_builder/sql.ex) 接收已授权的 Ecto 查询、内部树、字段声明、预算与选项。先校验整树，再把一条完整的 dynamic 谓词追加到已有条件。返回 `{:ok, query}` 或 `{:error, reason}`，不执行查询。领域负责授权、资源分支、命名 binding、字段映射与统计可用性。

```elixir
fields = %{
  upvotes: %{
    type: :integer,
    ops: [:eq, :gt, :gte, :lt, :lte],
    nullable: false,
    source: {:value, dynamic([reaction: r], coalesce(r.count, 0)), :integer}
  }
}

Helper.QueryBuilder.SQL.filter(authorized, {:gte, :upvotes, 10}, fields, limits, now: anchor)
```

| 声明                           | 构造与边界                                                                                                                                           |
| ------------------------------ | ---------------------------------------------------------------------------------------------------------------------------------------------------- |
| `{:field, binding, column}`    | 从命名 binding 读取持久化字段及 Ecto 类型，拒绝缺失 binding、未知列与虚拟字段。枚举、引用支持 eq 和 in，布尔支持 eq。                                |
| `{:value, dynamic, ecto_type}` | 领域计算值显式声明参数类型。整数、浮点与 UTC 时间支持 eq、gt、gte、lt、lte。                                                                         |
| `{:predicate, fun}`            | 领域函数接收操作和已处理的值，返回 tagged dynamic 或错误。关联使用针对当前 binding 的 EXISTS，保留空关联行。                                         |
| 文本与空值                     | contains、prefix 采用 ILIKE，依次转义反斜杠、百分号、下划线，再添加通配符。可空字段显式声明 is_null。叶子先将 NULL 归为 false，再组合 and、or、not。 |
| 时间                           | within 要求传入固定 UTC now，使用左闭右开区间。保留参数微秒精度。自然日边界由调用方提供，使用 gte 和 lt。                                            |

默认 `mode: :pagi` 拒绝已有 order_by、limit 或 offset，返回 invalid_pagination_query。普通列表显式传 `mode: :list`，保留调用方的排序与截断。未识别模式返回 invalid_mode，缺失映射或回调返回形状不符时返回 invalid_mapping。字段表与回调只接受领域内部声明。Search 负责外部输入映射和预算，Pagi 负责最终排序。

[PG 对照](../../backend/api/test/helper/query_builder/sql_test.exs) 覆盖授权外同名、字面量参数、NULL 下的 NOT、空关联和当前绑定。固定 2024-03-01 UTC 正午向前一天，闰日同秒三行按时间和 ID 降序分两页，total_count 均为 3。纯窗口测试另覆盖月末、微秒精度和日历下界。

[Stats 对照](../../backend/api/test/helper/query_builder/stats_filter_test.exs) 在测试内复现领域连接和就绪检查，用 search_counts/2 逐项核对。11、9、30、10 和合法零票按 gte 10 保留 A、C、D。双绑定按社区分别确认。缺 ArticleStats、修复中、正 revision 缺 ReactionStats 均在 NOT 或 OR 前返回 source_unavailable。Gate 先排除隐藏目标。批量检查和候选过滤分别执行一条 SQL，逐项参考读取在采样之外。

基线 0f5eee301 本地隔离库单次样本，五个候选，seed 621213，max_cases 1。两次 SQL 分别为 7949 和 2753 微秒，连同编译和结果读取共 11653 微秒。此样本只用于核对查询形状与次数。Search 批量回读、并发一致性、候选补取、续页与入口预算由 06 联验。Q3、Q4 才接入具体列表。

```bash
MEH03_Q2_REPORT=1 MIX_ENV=test mix test test/helper/query_builder/{expression,sql,stats_filter}_test.exs --seed 621213 --max-cases 1
```

## Q3 · CMS 现役入口

本批以 `b716e5ff3` 为基线。未接入 Search。已有文章分页合同继续限定允许键，条件经 Gate 范围后构造。下列变动只涉及已核实的生产调用。

- [文章分页](../../backend/api/lib/groupher_server/cms/articles/pagination.ex) 共用一份授权条件构造列表与去重绑定计数。按当前 binding 的 EXISTS 匹配任一标签。空单标签或空列表沿用无筛选行为。分类连接 PostState，公开合同拒绝 status、旧标签键和非法排序。upvotes 由 article_reaction 提供，views 由 article_stats 提供。Pagi 按相应指标和 binding_id 决胜。
- [自然时间窗口](../../backend/api/lib/helper/query_builder.ex) 统一按 UTC 日期计算日、周、月、年起点和下个周期起点。旧闭区间末尾为 23:59:59.999999，改为下一日零点前。文章列表一次捕获日期，通过 SQL.filter 编译 gte、lt。计数、普通列表、置顶共用边界。通用 Helper 保留原 sort、first 及未知键处理。
- [已发布评论](../../backend/api/lib/groupher_server/cms/comments/query.ex) 移除去掉 sort 后的空过滤。作者、线程、Gate 和父绑定范围先于 Pagi。
- [CMS.QueryBuilder](../../backend/api/lib/groupher_server/cms/query_builder.ex) 只保留空条件和分类 slug。社区分页和默认推荐接收 tagged 结果。默认推荐保持 pl 分类、排除 Home、去重、降序限量及另查 Home。移除无调用的 domain_query 与两处 load_inner_users。旧的跨绑定标签 join、文章排序空分支与枚举兜底退出通用入口。
- [标签组](../../backend/api/lib/groupher_server/cms/communities/tags/query.ex) 在领域查询中处理 community、community_id 与 thread。双社区条件取交集。非法线程返回空集，未知键返回错误。组和预加载标签均按 index、id 升序。种子调用与 LiteHome 测试移除原先被忽略的 page、size。

[领域回归](../../backend/api/test/groupher_server/cms/query_builder_test.exs) 及 Q0 定向用例在独立库运行。seed 621213，max_cases 1，16 项通过，6 项排除。先后两次使用相同的 13 个采样场景，逐场景比较 SQL 文本和返回行数的多重集，全部一致。部分关联预加载的执行先后不同。测试逐次生成夹具，同一批内用实际 ID 核对排序和计数。

| 入口                      | SQL 次数 | 本次耗时，微秒 |
| ------------------------- | -------: | -------------: |
| 标签组                    |        4 |            955 |
| 已发布评论默认升序 / 降序 |    7 / 7 |  78600 / 72508 |
| 父文章不可见              |        3 |          65158 |
| 当前绑定两标签            |        7 |          23432 |
| 社区分类分页 / 默认推荐   |    2 / 2 |    3635 / 3991 |
| 自然日与置顶              |        9 |          22527 |

自然日样本的计数、列表和置顶 SQL 均绑定起止参数，分别比较 `>=` 与 `<`。上述耗时是单次本地样本，Q5 再核对执行计划与完整分页对照。

```bash
MEH03_Q0_REPORT=1 MIX_ENV=test mix test test/groupher_server/cms/query_builder_test.exs test/groupher_server/seeds/tags_test.exs test/helper/query_builder/baseline_test.exs:16 test/helper/query_builder/baseline_test.exs:45 test/helper/query_builder/baseline_test.exs:80 test/helper/query_builder/baseline_test.exs:121 test/helper/query_builder/baseline_test.exs:137 test/helper/query_builder/baseline_test.exs:285 test/helper/query_builder/baseline_test.exs:305 test/helper/query_builder/baseline_test.exs:635 --seed 621213 --max-cases 1
```

### Q3 · 计划采样和完整种子

独立库用 Repo.explain 的 analyze、buffers 和 map 格式采样。分类直接取 CMS.query_builder_filter_pack 的公开社区范围。标签与计数用 public_binding_ids、当前社区、关联 EXISTS 和 SQL.filter 的 UTC 自然日条件构造最小对照范围，省去列表展示投影、置顶和预加载。每组只有一条命中记录，不能据此外推生产耗时。

| 查询           | 根节点      | 返回行数 | 共享命中块 / 读取块 | 执行时间，毫秒 |
| -------------- | ----------- | -------: | ------------------: | -------------: |
| 公开社区分类   | Hash Join   |        1 |               6 / 0 |          0.318 |
| 当前绑定与标签 | Nested Loop |        1 |              20 / 0 |          0.845 |
| 去重绑定计数   | Aggregate   |        1 |              20 / 0 |          0.328 |

两个文章计划都含 5 个 Index Only Scan、3 个 Index Scan 和 6 个 Seq Scan。完整种子命令为 `MIX_ENV=test mix test test/groupher_server/seeds --include later --seed 621213 --max-cases 1`。309.9 秒，14/15 通过。FullCommunityTest 在 300 秒超时，堆栈为评论点赞经 Gate 加载父 Doc 时等待 PostgreSQL。常规标签组、LiteHome 和删除社区种子已通过。另有 LiteHome 原有 seed_summary 类型警告。保持原受管测试库，另用 b716e5ff3 源码归档及叠加 Q3、Q4 变更的候选归档各建空库，迁移 911 项，版本清单一致。使用同一观测脚本、同一 seed、同一用例和原 300 秒限制。两个归档的 FullCommunityTest、完整社区和评论种子、点赞以及 Gate 加载源码逐项一致。候选采用本树变更文件，未复制其他 checkout。临时归档和隔离库保留用于复验。

| FullCommunityTest:26 | 入口耗时，秒 | SQL 次数 | 查询耗时合计，秒 | comments 查询次数 |
| -------------------- | -----------: | -------: | ---------------: | ----------------: |
| b716e5ff3            |        207.2 |   711529 |          171.892 |             47804 |
| Q3、Q4 候选          |        210.3 |   711532 |          173.798 |             47804 |

两轮均完成种子生成，在原第 75 行返回 unsupported_artiment。测试传递的文章投影缺少 thread，导致 counts 返回错误元组，随后 Map.fetch! 报错。该失败基线已存在。单次耗时不能排除首次超时的环境影响，未据此更改生产逻辑或超时参数。

仅修复 FullCommunityTest 的投影和统计准备后，在同一候选归档的隔离库按原 seed 单独复测。按 binding.inner_id 取首篇文章，投影携带 thread，分发首批互动事件并发布首篇文章和首条评论的点赞统计。原断言和 300 秒限制保留。复测 1 项通过，283.1 秒，711654 条 SQL，累计查询耗时 241.441 秒。一次通过不足以证明超时已消除。

## Q4 · 用户选择、订阅和贡献

- [字面量构造](../../backend/api/lib/helper/query_builder/text.ex) 由 SQL.filter、Accounts 用户选择和 CMS 管理员候选共同使用。登录名或昵称按中段 ILIKE 匹配。保留空串匹配非 NULL 值、空白按原字符匹配、ID 降序和最多 15 条。原先可以扩大匹配范围的百分号、下划线和反斜杠改为字面量。NUL 或非法 UTF-8 在执行前拒绝。管理员授权、成员与 pending 排除先于文本 OR 和限量。文章共同作者也调用 Accounts.search_users，沿用该入口的字面量行为。
- [订阅 Dataloader](../../backend/api/lib/groupher_server/accounts/query/dataloader.ex) 对表名与 schema 组合键及单独 schema 键使用同一份订阅过滤，返回 CommunitySubscriber。原组合键错误返回 Community，单独 schema 键忽略 first。两种实际 loader 均核对关联归属、排序与限量。正式订阅分页继续从各自授权入口读取。
- [贡献窗口](../../backend/api/lib/groupher_server/analysis/contribution/query.ex) 按 inserted_at 取 UTC 日历范围。用户回溯六个月并限制业务日期，社区回溯 30 天。起点为目标日零点，终点为次日零点且不含。查询和摘要共用一次捕获的日期。已对照闰日、月末、正午、前一秒和截止点，缓存命中不执行 SQL。

隔离库联合回归 64 项通过，6.9 秒，seed 621213，max_cases 1。以下为一次采样，时间为入口墙钟耗时。新基线 7febdf042 增加消息迁移后，加入 tags_test.exs 复验 66 项通过，6.8 秒。

| 入口               | SQL 次数 | 结果               | 耗时，微秒 |
| ------------------ | -------: | ------------------ | ---------: |
| 用户选择           |        1 | 15 人              |        427 |
| 管理员候选         |        6 | 15 人              |       4693 |
| 无权限的候选请求   |        5 | 拒绝，未执行 ILIKE |       1021 |
| 两个社区的订阅批次 |        1 | 两条订阅关系       |       2191 |
| 用户贡献           |        1 | 一条记录           |        219 |
| 社区贡献摘要       |        1 | 31 天              |        170 |
| 缓存命中           |        0 | 同一摘要           |          2 |

```bash
MEH03_Q0_REPORT=1 MIX_ENV=test mix test test/helper/query_builder/baseline_test.exs test/helper/query_builder/{sql,expression,stats_filter}_test.exs test/groupher_server/analysis/contribution/contribution_test.exs test/groupher_server_web/query/accounts/search_test.exs test/groupher_server/cms/query_builder_test.exs test/groupher_server/seeds/tags_test.exs --seed 621213 --max-cases 1
```

## Q5 · 顺序、边界与历史对照

在独立测试库以同一 seed 621213 和单并发执行。历史对照使用 b716e5ff3 的 Q0 测试和本批 15 个受影响模块，在一次性 VM 中加载源码，14 项通过。候选使用正常 Mix 测试，包含当前 17 个基线用例。两个进程分别生成夹具，逐组按身份核对顺序与总数，不能直接比较各自生成的 UUID。历史进程的编译器对已移除的 ORM.find_all/2 发出警告，运行时历史定义已加载并实际执行。

- 48 个共有采样键的 SQL 次数均一致。按 SQL 文本与返回行数的多重集核对，32 个完全一致。45 个行数一致。两处特殊字符和空词的行数不同，空词样本从 3 人扩展到 7 人。空词仍按 ID 降序限量。旧单标签与新单标签的社区和 EXISTS 条件先后顺序可变，绑定结果和计数一致。
- 用户选择、管理员候选继续保留授权和限量。字面量匹配使百分号样本从 3 人变为 1 人，下划线从 2 人变为 1 人。订阅批次从 Community 改为 CommunitySubscriber，保留按父键独立取首行。自然日上界从闭区间末微秒改为次日零点开区间。历史误过滤仅作为反例保留在文档中。
- 复核 lib、dev、priv、test 的调用，ORM.find_all/2 仅用于四个评论表情测试与旧反例。已移除该函数。四个用例按 comment_id 和 user_id 显式查询，无 limit。新增同评论双用户反例，双方各有一条 heart，指定用户只返回一条，矛盾条件返回空集。Helper.filter_pack 仍供订阅关系使用，保留其原有排序、时间和 first 语义。

| 样例           | 历史 / 当前 SQL 次数 | 历史 / 当前耗时，微秒 |
| -------------- | -------------------: | --------------------: |
| 文章 upvotes   |                8 / 8 |         25984 / 29493 |
| 文章 views     |                7 / 7 |         21197 / 23116 |
| 当前绑定双标签 |                7 / 7 |         26030 / 73856 |
| 当日与置顶     |                9 / 9 |         23371 / 22458 |
| 评论默认升序   |                7 / 7 |         94646 / 93353 |
| 分类社区       |                2 / 2 |           2841 / 2331 |
| 管理员候选     |                6 / 6 |           3417 / 2321 |
| 订阅批次       |                1 / 1 |           10543 / 787 |

以上是单次样本。历史进程只跑 Q0 夹具，现行进程同时运行其他领域测试，缓存和执行顺序不同，不能据此给出性能增减结论。

**分页。** 社区同秒同分及两条 NULL 的样本，按 most_views 和 least_views 执行 1→2→1，单页两行，总数 4。计数 SQL 无排序，条目 SQL 只有一组 ORDER BY，按 views 的显式 NULL 位置、inserted_at 和 ID 决胜。文章同秒样本使用 asc_inserted 与 desc_inserted 分别遍历两页，按 binding_id 决胜。游标仅支持 first/after，before/last 按现役合同返回 invalid_config_context。这里的双向读取覆盖排序方向和 offset 回读。标签聚合内部按标签 index/id 排序，与外层分页排序独立。

**计划。** Repo.explain 在同一夹具对照旧订阅 join 与当前关系行、旧闭区间与新开区间。均返回一行，磁盘读取块为 0。订阅两者均为 Limit，命中块 4→1，执行 0.052→0.016 毫秒。单文章时间边界均为 Seq Scan，命中 1 块，执行 0.014→0.020 毫秒。公开社区分类 Hash Join 使用 categories_raw_index 与 communities_pkey，命中 6 块。字面量用户选择 Limit 命中 4 块。此处只比较小夹具的过滤范围，未包含完整分页投影和预加载。

**回归。** 合并前 148 项通过，20.2 秒。范围包含 QueryBuilder、四种评论表情、文章分页、Pagi、贡献、GraphQL 用户选择、CMS 条件与标签种子。完整社区种子的独立复测见 Q3。

在 #692 合并基线 3adcbd1e0 上补齐两项 EventHub 迁移后复验。第一组 149 项通过，19.8 秒。第二组 9 项通过，2.1 秒。两组共 158 项，均使用 seed 621213 和单并发。

```bash
MIX_ENV=test mix test test/helper/query_builder test/groupher_server/cms/comments/emotion test/groupher_server/cms/articles/pagination_test.exs test/helper/orm/pagi*test.exs test/groupher_server/analysis/contribution/contribution_test.exs test/groupher_server/seeds/tags_test.exs --seed 621213 --max-cases 1
MIX_ENV=test mix test test/groupher_server_web/query/accounts/search_test.exs test/groupher_server/cms/query_builder_test.exs --seed 621213 --max-cases 1
```

## 验证命令

仓库根生成候选清单，再结合结构调用关系核对，不以文本命中数判定完成。

```bash
rg -n 'QueryBuilder|filter_pack|recent_inserted|load_inner_users|domain_query|ilike[(]' backend/api/lib backend/api/test
pnpm check:backend-context-v2
pnpm check:cms-query-boundary
```

在 backend/api 使用隔离测试库。Q0 先跑已有用例，Q2 起增加新目录，Q3/Q4 分别运行相关入口，Q5 汇总。参照[后端 SQL 验收](../../.agents/skills/backend-sql-performance/SKILL.md)与[验证指南](../infra/tooling/validation.md)。

```bash
mix test test/groupher_server/cms/query_builder_test.exs test/groupher_server/cms/articles/pagination_test.exs
mix test test/groupher_server_web/query/accounts/search_test.exs test/groupher_server/analysis/contribution/contribution_test.exs
mix test test/helper/query_builder
mix compile --warnings-as-errors
mix lint.style
mix lint.context
```

每批记录提交、用例路径、测试结果、SQL 证据及保留原因。没有对应现有断言的场景随迁移补测试，不将改造扩大到全部 Ecto 查询。
