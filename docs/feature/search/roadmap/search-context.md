# 顶层 Search 的查询协议与产品入口

> 状态：planned

[当前实现](../README.md) · [旧 Artiments 方案](artiments-refactor.md) · [FrontDesk Project](../../front-desk/roadmap/project.md) · [实施顺序和验收](../../../migrations/frontdesk-project-search.md)

当前 [GraphQL resolver](../../../../backend/api/lib/groupher_server_web/resolvers/cms/search.ex) 的内容查询没有传入 viewer，[Query](../../../../backend/api/lib/groupher_server/cms/search_artiments/query.ex) 要求非空文本且仅支持相关性排序。下文定义新目标，不承担旧接口和旧数据兼容。禁止直接将公开搜索扩展到私有内容而跳过授权设计。

## 入口与职责

Search 与 CMS、Accounts、Monitor 平级。它接收结构化查询，校验可用范围并调用领域根门面。领域也可以独立复用 [QueryBuilder](../../../migrations/query-builder.md) 的表达式与构造工具。SQL、权限判断和业务表留在各自领域。

```text
Workspace / Editor / GraphQL / AI / MCP
                     |
             trusted ctx + Query
                     |
     +---------------+----------------+
     |               |                |
 Search.run    Search.suggest   Search.capabilities
  one page      small groups     allowed options
     |               |                |
     +---------------+----------------+
                     |
              static Registry
          /          |                  CMS       Accounts     Monitor
```

- `Search.run(query, ctx, pagi)` 返回一个可独立排序的结果页。
- `Search.suggest(query, ctx)` 按来源限量，执行失败的组独立返回错误，详见[建议分组](query-contract.md#建议分组)。全局“全部”使用分组预览，“查看更多”带该组条件进入 run。
- `Search.capabilities(ctx)` 供当前入口绘制可用资源、筛选和排序。菜单与命令由前端 Module Registry 提供。

## 静态注册与动态能力

应用静态登记 CMS、Accounts、Monitor。启动时调用 `Search.registry(providers)`，把返回的只读表放入可信 Ctx。Search 遍历根门面的 search_resources/0，以提供声明的模块为调用目标。下例省略字段和排序明细。

```elixir
# CMS
def search_resources do
  [%{resource: :artiment, index: true}, %{resource: :community}]
end
```

index: true 表示由 Search 维护全文索引。省略时领域自行查询，仍可使用任意内部索引。启动时检查重复键、字段类型、操作符、排序和声明所需函数。Registry 只汇集声明，具体匹配哪些列由文档生成方或领域查询决定。请求时按入口和所选社区批量求部署策略、模块、权限和实际执行能力的交集，避免逐字段或逐社区查库。执行前重新校验。capabilities 只用于发现选项。发现后撤销资源访问权，run 和 suggest 均须在检索前拒绝。若召回后才撤销某条记录的权限，CMS 在确认候选时按当前 Gate 排除该项。

[Provider](../../../../backend/api/lib/groupher_server/search/provider.ex) 声明资源、字段、排序和默认顺序。每个根门面的 search_capabilities/1 一次返回该领域各资源的组合列表。每项携带 community、枚举 selectors、字段到可用操作的映射和 sorts。Search 先按可信入口和社区范围筛选，再按已知枚举收缩组合。未知条件在 NOT 下仍保持未知。每个合法组合必须支持全部谓词。日志只在 Monitor 入口发现，拒绝交 audit_denied/2。索引声明还需提供 engine，fetch/4 返回有序候选和耗尽标记，version/0 提供排名与重建版本。

Artiment 声明 dimensions 为 [:type, :thread]，每个组合都须给出这两个选择值。type 区分 article、comment，thread 区分 post、doc、blog、changelog。评论沿用父文章线程，单独校验权限和字段。是否开放 Ticket 由 CMS 明确声明，不能因 Mentions 支持 Ticket 就自动纳入搜索。公开范围、私有范围和资源回读由领域提供。Registry 不再维护第二份资源枚举。

## 跨社区能力

S3 在独立测试入口注册 Accounts、CMS 和 Monitor 的领域门面。现行 GraphQL 入口仍按原有授权和配置运行。服务端绑定身份、用途、授权范围，执行时重新发现。直接查询以 [Search.Direct](../../../../backend/api/lib/groupher_server/search/direct.ex) 统一组合关键词与结构条件，分页交给 Pagi。签名游标绑定身份、入口、用途与有效范围，恢复首屏时间锚点。

| 资源                                                                                         | 可信范围与字段                                                                       | 执行方式                                                                                             |
| -------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------ | ---------------------------------------------------------------------------------------------------- |
| [用户](../../../../backend/api/lib/groupher_server/accounts/search/directory.ex)             | 全局公开身份字段。编辑器和提及核验登录身份，提及入口另需可信 mention_user_ids 目标集 | login、nickname 字面量中段匹配，先授权再限量。显式社区条件拒绝                                       |
| [社区](../../../../backend/api/lib/groupher_server/cms/communities/search.ex)                | Gate 当前可见社区与可信社区引用取交集，公开 title、slug                              | 按稳定引用选择，改名后回读最新值                                                                     |
| [文章和评论](../../../../backend/api/lib/groupher_server/cms/search_artiments/structured.ex) | 仅公开结构条件，单类型、单线程，按社区模块和当前绑定确认                             | 文章支持状态、标题、绑定标签及票数，评论支持可见状态与创建时间。排序以 ID 和绑定决胜，双绑定分别计数 |
| [日志](../../../../backend/api/lib/groupher_server/monitor/logs/search.ex)                   | Monitor 入口按单社区或平台 Passport 授权，未知和跨范围拒绝                           | 事件、级别、耗时和发生时间过滤，固定 Cursor。执行与拒绝各记录一次审计                                |

提及授权名单目前由服务端夹具提供，未收到可信证据时拒绝，真实用途接入需核对提及来源权限。结构查询只消费当前公开统计。索引全文、历史实例、增量权威修订及唯一写权分别按 S2.3、S4.1 和联合切换验收。

先按当前身份允许发现的每个社区独立计算有效能力，再向 UI 展示并集及适用社区。字段、运算和排序也保留范围。不得用一个全局布尔值描述所有社区。

```text
          Post   Doc   Changelog
A           +     +        +       -> Doc 或 Changelog
B           +     +        .       -> Doc
C           +     .        +       -> Changelog

capabilities(ctx) -> Doc [A,B] / Changelog [A,C]
```

新查询与保存后重放使用同一规则。按当前授权和启用状态展开合法的（社区、类型）组合，再在每个组合内求值原筛选树。上例选 A、B、C 的 Doc 与 Changelog 得到四组；单选 B 的 Changelog 没有合法组合，返回 capability_unavailable。显式空社区列表仍按查询合同返回空集。首版不提供任意配对或严格模式。合法范围内没有匹配记录是正常空结果。

合法组合上的字段或运算不受支持时拒绝，不能删掉谓词或将未知条件当 false 后交给 NOT。执行前重算有效范围，游标绑定范围变化后失效；发现接口不得暴露无权社区。

先检查请求的资源权限和字段，再按每个分支的合法组合缩小范围。以下独立夹具中 A、B 都可访问，只有 A 启用 Doc。

| 请求                                | 执行前判定                                       |
| ----------------------------------- | ------------------------------------------------ |
| A、B 查 Doc                         | 只执行 A 的 Doc，不能把 B 扩展为其他类型         |
| 仅 B 查 Doc                         | 返回 capability_unavailable                      |
| A、B 查 Doc，同时请求无权访问的 Log | 整单拒绝，不执行 Doc 检索，保留拒绝审计          |
| A、B 查 Doc，使用非法字段           | 整单拒绝，不丢弃条件                             |
| 合法请求显式传 communities: []      | 返回空结果，不使用默认范围，不跳过权限和字段校验 |

## 领域 Provider 回调

用 Elixir behaviour 约束资源声明和查询。由根门面委托给领域内部实现。新增普通能力目录时按[模块规则](../../../rules/be-context-module-structure.md)提供同名入口。

```elixir
# 以下均是内部调用示例
CMS.search(query, ctx, pagi)         # {:ok, page}
CMS.search(query, ctx, candidates)   # {:ok, hits}
Accounts.search(query, ctx, pagi)
Accounts.suggest(query, ctx)
Monitor.search(query, ctx, pagi)
```

两种 search/3 调用分别写 @spec，失败统一为 {:error, reason}。[产品入口](query-contract.md#分页与排序)确定分页配置，社区选择只改变查询范围。领域分页接收 Pagi.Params.t() 或 nil。nil 表示由领域 Pagi 按配置补默认值，[] 只表示没有候选。候选列表仅由 Search 根据索引命中构造。GraphQL 和其他外部入口不得直接传入，CMS 仍须校验权限和版本。只有支持对应操作的资源才承担相应分支。相同 arity 无法靠函数存在性证明输入形状，须用合同测试逐资源验证。suggest/2 仅在领域直接提供建议时实现。索引资源还需批量枚举 scan_keys、生成 documents 和确认候选。详见[执行路径](execution-and-indexing.md)和[分页合同](query-contract.md)。

## 检索能力

| 层级          | 验证内容                                                                                                                                                                                                                                             |
| ------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 纯 PostgreSQL | 无可选扩展、无外部网络。结构化筛选、中文子串、中英混合词、英文 FTS、用户名、重复标题、基础排序和摘要都可用                                                                                                                                           |
| 可选本地增强  | 对照 [pg_trgm](https://www.postgresql.org/docs/current/pgtrgm.html)、[PGroonga](https://pgroonga.github.io/)、[pg_jieba](https://github.com/jaiminpan/pg_jieba)、[pg_search](https://github.com/paradedb/paradedb)。逐一记录版本、匹配质量和执行成本 |
| 可选外部增强  | 分词、全文引擎、Embedding、向量检索和重排可分别引入。核对错误、超时、断网和数据出域，基础部署不需密钥                                                                                                                                                |

## 产品用例与责任

```text
输入 [[Docker --> suggest --> Artiment + User --> 选中 identity + locator --> 授权预览
输入 @alex   --> suggest --> User
输入发帖标题 --> suggest --> 相似 Post --> 查看 / 投票 / 继续发布

筛选器 --> Query --> Saved View --+--> 侧边栏
                                  +--> Workspace 列布局 (Deck)
                                  +--> 后续订阅 / 报告
```

| 场景        | 产品验收                                                                                                                                      |
| ----------- | --------------------------------------------------------------------------------------------------------------------------------------------- |
| 编辑器      | 未知类型时跨文章、评论和用户；明确 Doc 时只查该类。评论跳到父路径中的具体编号                                                                 |
| 重复问题    | 输入防抖、取消旧请求，已有答案可打开，失败不阻塞提交                                                                                          |
| 菜单与命令  | 固定 Workspace 菜单仍可按标签、别名、翻译检索。Module Registry 提供页面和操作，远端只查资源。关闭模块后菜单、筛选、引用和后端均不再允许该能力 |
| Monitor     | 时间窗口和结构过滤交给 Monitor，沿用读取审计。日志不混入公开搜索。level、duration、overwrite 等先核实领域字段再声明                           |
| AI / MCP    | 先发现有效能力，再执行同一查询。客服身份只访问允许的公开 Doc 和 Changelog，拒绝内部 Roadmap                                                   |
| View / Deck | 保存无关键词的高优 Bug 筛选。两位成员各按自身身份执行。布局由 Workspace 保存，Search 不接受 deck_id                                           |

普通检索可独立交付。后续 M1 仅向受控调用方提供 [Search.match/3 和 Search.batch_match/3](query-contract.md#单资源匹配)。[Subs](../../subs/README.md) 管理社区、资源及话题规则、触发时机与首次命中，[Messaging](../../messaging/README.md) 处理消息与渠道。Analysis 负责历史趋势。实时 Deck、报表和 AI 推理不在本次范围。
