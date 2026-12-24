# QueryBuilder 通用查询表达式与 Ecto 构造工具

> 状态：planned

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

以下为目标内部形状。外部 JSON 只由 Search 定义，资源名、字段名和操作符经过白名单映射。普通列表调用方可以直接构造同一棵树，不需要 Search.Ctx。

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

- [ ] **Q0，无前置。** 根目录运行下列清单，追踪别名、根 Facade、委托、导入和测试。逐入口记录支持字段、默认值、未知条件、排序、limit、权限来源、SQL、返回 ID 顺序和总数，分类为复用、增强、领域保留或无调用。核实 domain_query/2 是否存在真实调用。先报告，不设硬门槛。
- [ ] **Q1，依赖 Q0。** 区分分页排序描述与非分页 SQL 输出，实现 Expression 与类型校验，建立表驱动测试。覆盖嵌套逻辑、同字段多次出现、非法枚举、NULL、未知操作、预算边界和跨字段类型。独立执行不需要数据库，失败请求不能进入编译。
- [ ] **Q2，依赖 Q1。** 根据 Q0 的重复点实现过滤、时间和文本构造，交付支持的操作矩阵。断言 Pagi 输入无预置 order_by 或 limit，普通列表可独立排序。新增 test/helper/query_builder/ 下的纯函数及 PG 测试。固定 UTC 正午、月末、闰日和相同时间戳；验证绑定参数、授权外同名行、空关联、LIKE 特殊字符与两页无重漏。用参考求值结果对照实际 PG 返回的 ID。
- [ ] **Q3，依赖 Q2。** 先锁定双社区、多标签、无标签、分类和状态的期望，核对当前 binding、任意或全部命中及分页计数，再合并等价子句。逐个确认 upvotes/views 是否由其他位置排序。缺失支持时明确拒绝，不能静默放行。保留独立的领域查询，删除确认无调用的空钩子。
- [ ] **Q4，依赖 Q2。** 接入 Accounts 用户选择和 CMS 管理员的共同文本匹配，回归 Dataloader 及贡献窗口。验证中文和英文中段、前缀、空词、特殊字符、同名排序、用户选择上限 15 与管理员权限。若与 Q3 共改 CMS 文件按函数交接。
- [ ] **Q5，依赖 Q3、Q4。** 检查分页 SQL 的排序只来自 descriptor，覆盖同分、NULL、翻页和反向读取。用 Q0 同夹具对照 ID、顺序、总数、SQL 次数、行数、耗时与执行计划。明确记录批准的行为变化及原因。回归时撤回受影响的调用方迁移并保留失败夹具；不新增旧语法适配或双执行分支。确认无遗漏调用方后删除重复路径并更新操作矩阵。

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
