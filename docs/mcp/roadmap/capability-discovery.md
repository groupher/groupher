# Batch 0 · 业务能力与工具发现

> 已实现显式注册和隔离发现实验，发现入口默认关闭。下文保留实验设计。基线为 dev 的 `48a907c69`。现行入口见 [MCP 指南](../README.md)和[授权合同](../authorization.md)。

> **当前交接**：绑定从 Phoenix 导出固定文档、输入约束、返回投影、资源范围、读写类型、业务动作和渠道要求。现有 53 项工具已按[合同补全与验收](../../architecture/roadmap/graphql-operation-contracts.md#合同补全与验收)完成本地迁移，沿用已完成的实验基线。本文只负责 MCP 渠道的注册、发现与执行。

## 为什么在扩展前做这个决定

用户问「xx 社区最近七天的访问主要来自哪些渠道」，今天可直接调用
`community_analysis_sources({community:"xx", days:7, dimension:"CHANNEL"})`。
用户问「有没有人讨论过导入失败」，今天的五个工具都不能回答。前者需要分析数据，后者需要获准搜索社区内容。增加发现入口本身不会增加任何数据权限。

讨论中的扩展草案列出公开读取 24、Ticket 26、内容写入 10、Docs 30、历史与关联 12、运营读取 24、运营写入 31，共 157 项候选业务动作。这是规划输入，未纳入本基线的正式合同。按每个动作注册一个工具推算，连同现有五项会有 162 个业务工具，另计可选 Feedback。这里有三个独立问题。

```text
tools/list          -> client        -> model context
    |                     |                  |
    | schema bytes        | lazy loading?    | visible tokens
    v                     v                  v
catalog size          client policy      selection cost

tools/call -> result page 1 -> model -> result page 2 -> model -> answer
                    |                         |
                    +---- intermediate data --+
```

客户端可以只展示部分 Schema。完整目录字节数无法直接推导模型实际输入。按需发现可能节省初始上下文，也会多一次往返。分页和中间结果属于另一笔成本，需要分开测量。

[Cloudflare Code Mode](https://blog.cloudflare.com/code-mode-mcp/) 用 search 和 execute 覆盖大规模 API。Groupher 借鉴按需加载操作说明的做法。Batch 0 只验证只读发现与分发，保留当前五个直接入口。高风险写入必须显式注册。禁止模型提交 GraphQL、选择任意字段或拼装 Mutation。暂不接收脚本或工作流。

**决策**：0B 从后端导出合同派生 MCP 能力目录，供显式工具和合同生成复用。0C 只在隔离配置中启用 find_queries / run_query，0D 决定是否推广。沙箱继续暂缓。即使实验未通过，目录和显式入口仍独立工作。

## 三个概念与当前调用路径

- **业务能力（Capability）**描述用户能完成的动作，定义输入、最小结果、权限、读写性质和固定操作映射。
- **MCP Tool** 是客户端能在 `tools/list` 看到的入口。一个显式工具可直达一个能力，一个通用只读入口可分发多个能力。
- **GraphQL Operation** 是 Phoenix 允许的固定请求。一个能力可按有限枚举选用多个已登记文档，每次请求只能命中其中一个。

```text
today
  stdio / HTTP -> createServer -> TOOL_MANIFEST -> registerTool per entry
                                       |
  tools/call -> handler -> variables + fixed document
                        -> /mcp/graphql -> Operation.validate -> policy -> resolver

proposed
  tools/list -> direct entries + find_queries + run_query
  tools/call
     +-- direct read ------------------------+
     +-- find_queries -> authorized metadata |
     +-- run_query -> discoverable read only +-> strict input -> fixed operation
     +-- explicit write -> domain checks ----+                         |
                                                                       v
                                                     Phoenix authorization + quota
                                                                       |
                                                                       v
                                                             minimal projection
```

从 [server.ts](../../../backend/mcp/src/server.ts) 的注册循环到 [manifest.ts](../../../backend/mcp/src/manifest.ts)、[tools.ts](../../../backend/mcp/src/tools.ts) 和 [client.ts](../../../backend/mcp/src/client.ts) 可追踪现有请求。源站负责`固定文档匹配`和[策略校验](../../../backend/api/lib/groupher_server_web/mcp_graphql/policy.ex)。图中显式写入属于后续阶段。

## content 到底覆盖什么

`search_content` 拟检索指定授权社区内当前公开可读的文章和评论，包括回复。这里的 content 指用户发布的内容。它与 MCP 响应的 `content[]` 文本载体、用于发现能力的描述文本分别处理。

```text
find_queries("搜索讨论")  -> capability metadata -> search_content
search_content("导入失败", community="xx")
  |
  +-- ARTICLE -> POST | BLOG | CHANGELOG | DOC (published)
  |                +-> article path -> get_article
  |
  +-- COMMENT -> visible comment / reply on a visible article
                   +-> article path + comment id -> get_comment

excluded -> ticket records | draft | docs workspace | private notes
         -> users | analytics | monitor logs | other communities
```

首版不搜 Ticket 实体，公开工单也走专属入口。公开帖子提及工单只能命中帖子可见文字。Docs 只读已发布版本。评论与父文章均须可见。搜索结果只给类型、标题、限长片段、可读路径及续页信息，全文另取。

建议输入为必填 community、非空 text，可选 types、threads 与分页。类型限定 ARTICLE / COMMENT，thread 取上图交集，非法值拒绝。授权上限 `mcp.content.read` 已用于 1B，分析权限不隐含此权限。由后端从已授权 slug 解析 communityRef，调用方不能提交任意 scope。对照 [Search 指南](../../feature/search/README.md)和 [Schema](../../../backend/api/schema.graphql) 的 searchArtiments。开放前必须验证全文检索、命中归属、逐项可见性及公开版本一致性，不能把索引快照直接返回。撤下内容不得通过片段或计数泄露。任一条件未满足时不注册该能力。

## 注册表与入口选择

后端导出合同提供业务绑定，MCP 只补充展示与发现配置。manifest 是派生视图。将 SDK 注册视图与能力索引分别派生，避免维护两份操作说明。新增元数据由 TS 判别联合约束，启动时检查唯一性和引用完整性。

| 字段                                | 约束                                                                                               |
| ----------------------------------- | -------------------------------------------------------------------------------------------------- |
| name、domain、description、keywords | 稳定标识、领域、用途、中英文检索词。按名称去重                                                     |
| effect、exposure                    | identity 仅允许 read + direct。community 允许 read + direct、read + discoverable 或 write + direct |
| scope、permission                   | identity 或 community。社区能力必须引用已登记权限，依赖由源站复核                                  |
| inputSchema、variables、operations  | 严格参数校验、固定变量映射、有限枚举到固定文档的完整映射                                           |
| result、summaryFields               | 最小结果投影与监控允许记录的有限字段                                                               |

```text
candidate
  +-- missing contract or permission? -> do not register
  +-- write? --------------------------> direct + domain safeguards
  +-- frequent / identity / bootstrap? -> direct
  +-- specialized community read? ----> discoverable
```

例如 pages 已用 dimension 覆盖五种维度，继续复用。未来 list_articles 可由 thread 选定四份分页文档。合并前核对权限、结果语义和重试规则，不能用一个 action 参数把读取、删除和发布混在一起。find_queries、run_query 和可选 Feedback 是协议入口，禁止递归分发。

### 0A 如何推演目录规模

逐项分类与实测见 [候选能力与工具成本基线](tool-inventory-baseline.md)。

每批输出一份累计清单，记录候选名、去向、合并目标、延期原因与证据。每项只能计入直接读 R、直接写 W、可发现读 D、并入另一项 M、暂缓 H 中的一类。合并目标必须是保留项。协议工具单列，F 为启用 Feedback 时新增的工具数。

```text
N = R + W + D + M + H
A = R + W + D + F                  all direct
B = R + W + 2 + F                  D > 0, find_queries + run_query
C = B                              different discovery responses
A - B = D - 2
```

D 为零时不注册发现入口。现有五项全显式。假设 162 项中 R=10、W=60、D=72、M=12、H=8，关闭 Feedback 时 A 有 142 项，B 有 72 项。若将 30 个 D 改为 W，B 增至 102 项。两组是假设，用于展示写入口的影响。0A 必须以逐项分类替换假设，分别对累计 5、29、55、65、95、107、131、162 项输出 R/W/D/M/H/F、实际注册数、序列化字节和同分词器估算值。缺 Schema 标未知并报覆盖率。不能为了减少 W 放宽写入边界。

### 0B 派生视图

本阶段的实现以 [Registry](../../../backend/mcp/src/registry.ts) 装配五项现有只读能力，由 [manifest](../../../backend/mcp/src/manifest.ts) 派生直接工具视图。监控合同从 Registry 派生。五项现有能力仍全部显式注册，发现索引为空。固定操作各绑定一个能力，现有维度枚举共享同一个固定操作；多文档选择、按需分发以及对外版本摘要在对应能力接入时实现。

```text
backend/api -> GRAPHQL_OPERATION_CONTRACT -> generated MCP bindings
                                                   |
MCP presentation + protocol definitions -----------+
  +------------------------------------------------+
  v
CAPABILITY_REGISTRY
  +-- MCP_TOOL_MANIFEST -> SDK direct + enabled protocol entries
  +-- DISCOVERY_INDEX   -> discoverable community reads only
  +-- MONITOR_CONTRACT  -> allowed entry / capability / operation tuples
```

server.ts 用注册视图，tools.ts 先解析入口，再把已校验的能力与参数交给统一执行函数。每个直接业务工具只绑定一个能力。每个固定业务 Operation 反查唯一能力，内部权限查询归 find_queries 单独所有。Phoenix 从后端声明生成允许清单并独立校验，禁止从客户端动态注册。启动时拒绝非法组合与不可达能力（含 identity + discoverable、未注册直接工具、缺少发现索引或分发入口），逐项增加负例。测试检查重复归属、缺失映射、未登记或孤立操作。能力名稳定，registryVersion 由协议版本、入口合同及所有能力（含不在 SDK 列表内的可发现项）的公开定义、输入与结果 Schema、示例、领域、关键词、暴露方式和排序规则版本规范化排序后生成摘要。授权集合独立绑定游标，不参与该摘要。摘要随发现响应返回。只接受当前 Schema，参数过期返回 INVALID_INPUT 和重新发现提示，禁止旧参数分支。

### GraphQL Operation Contract 的复用边界

合同描述各渠道允许的固定操作及其请求和返回字段。以来源分析为例，模型只传业务查询名，服务端决定实际 GraphQL 文档。监控的 operation 保留 GraphQL 名。

```text
run_query.name = community_analysis_sources
  -> validate community + days + dimension
  -> McpAnalysisTrendSources -> analysisTrendSources -> resultSchema
```

Phase 0 在后端登记业务能力归属、选择器、channel、operationName、rootField、变量约束和批准的选集，生成各渠道绑定。共享 JSON 不保存可执行文档。CI 按渠道和操作名匹配两端清单，校验请求样本和返回字段，缺项、错名和投影漂移均报告。运行时仍由各渠道独立准入。

```text
MCP     TS bindings -> document + variables -> Phoenix validates document
Widget  TS client   -> ID + empty variables -> Phoenix selects document
                            |
                    per-channel CI checks
```

- [Widget 客户端](../../../frontend/widget/src/api/client.ts) 只传操作 ID 和空变量。[Phoenix 注册表](../../../backend/api/lib/groupher_server_web/widget/operations.ex) 持有固定文档。可据此生成 TS 操作名与根字段映射，结合[现有测试](../../../backend/api/test/groupher_server_web/widget_public_test.exs)验证已发布文档保持不变。保留安装 ID、来源和启用视图限制。
- [Apply](../../../frontend/apply/src/lib/graphql.ts) 与 [Core](../../../frontend/core/README.md) 可先在构建时检查命名操作、变量和字段，无需迁移浏览器会话或改用 MCP 路由。[Mock Server](../../../frontend/mock-server/README.md) 可用投影检查测试夹具是否缺少必需字段。
- 以上为后续复用建议。0B 仅改 MCP。复用 Phase 0 的生成器，禁止合并运行时允许清单、权限或配额。

## 第一条可验证的只读路径

先用现有 sources 能力做隔离实验。对照组保留五个工具。实验组只在测试配置中把 sources 改为 discoverable，加入 find_queries 和 run_query。两组使用同一份 GraphQL 文档、凭据和数据。这个小样本只验证语义等价，不能证明大目录收益。

```text
Agent              MCP                         Phoenix
  | find_queries(xx)|                             |
  |---------------->| fixed capability query      |
  |                 |---------------------------->|
  |                 |<-- effective permissions ---|
  |<-- top matches -|                             |
  |                 |        grant revoked        |
  | run_query(xx)   |                             |
  |---------------->| validate + fixed query      |
  |                 |---------------------------->|
  |                 |<-- denied by current grant -|
  |<-- tool error --|                             |
```

### 0C 隔离原型与验证记录

隔离原型只让 `community_analysis_sources` 进入发现目录。测试 runner 通过 stdio 或 HTTP SDK 调用，Phoenix 测试监听器单独启用 `mcp_discovery_experiment`。普通启动仍注册原有五项。试验中的 `find_queries` 支持检索摘要和按名详情，单项目录无需分页。失去社区分析权限时，内部查询返回授权错误。托管 Worker、独立 Auth、入口总限流及 Insights 已在本地托管实验验证，见[托管验收和 0D 协议对照](discovery-benchmark.md)。

```text
find_queries -> McpCommunityCapabilities -> discovery:credential_id
run_query    -> McpAnalysisTrendSources  -> grant:grant_id
                    both -> current Grant + Passport
```

在 Dev Hub 独立测试库中，将两类额度分别设为每分钟 1 次。stdio 先耗尽发现额度后仍可分析，HTTP 先耗尽业务额度后仍可发现。测试读取两个独立额度桶核对实际计数。撤去用户社区权限后，原 Grant 仍保留，查询名再执行时被拒绝。发现操作关闭、篡改投影或跨社区时在扣额度前拒绝。

授权发现的两次本地采样均为 7 条 SQL，请求耗时分别为 5.90 ms 和 148.11 ms。包括凭据、社区与实时权限读取、一次发现额度写入和一次审计写入。此采样不涉及真实分析供应商。

在 `backend/api` 运行 `MCP_DISCOVERY_SQL_EVIDENCE=1 mix test test/groupher_server_web/mcp_discovery_experiment_test.exs` 可复跑。

### find_queries

拟新增固定内部查询 McpCommunityCapabilities(community)，只返回本次凭据在该社区经 Grant 与当前用户权限复核后的能力权限键。复用身份上下文，禁止传 userId。授权查询本身须登记、计额和审计。未知社区与无授权社区对外统一拒绝，查询失败时不返回目录。首版不跨请求缓存。不把权限键、内部 ID 或 GraphQL 文档给模型。

授权查询只计算社区级上限。将 scope 与业务权限分开，先满足凭据范围，再要求该能力声明的所有社区权限键及依赖有效。未知键不授予权限。返回结果只说明可以尝试。无权访问具体资源时仍由业务入口拒绝。

```text
credential + grant + live community permissions
  -> effective permission keys -> registry filter -> discovery candidates
run_query (with or without find_queries)
  -> validate fixed operation -> recheck grant + live permissions
  -> resource scope / Gate / Lifecycle -> visible version or denial
```

以下是实验 C 的三种请求，每次都携带 community。严格联合 Schema 拒绝额外字段。按名详情仅允许 community、name 和必填 detail=full，name 为非空能力名。B 仅提供检索，不接受 detail。C 检索的 detail 可省略或为 summary。

```json
[
  { "community": "xx", "domain": "analysis", "limit": 3 },
  { "community": "xx", "query": "流量来源", "detail": "summary" },
  { "community": "xx", "name": "community_analysis_sources", "detail": "full" }
]
```

- 检索要求 domain、query 至少一个，同时出现取交集。domain 枚举为 community、content、ticket、docs、analysis、activity、review。query 去首尾空白后 1 至 100 字符。limit 为整数，默认 5，范围 1 至 10。先过滤权限，再按领域过滤。名称精确、同义短语、关键词命中数、描述包含依次排序，同分按 name。统一大小写和空白。只给领域时按 name 列举。
- 返回 registryVersion、items、可选 nextCursor。检索允许可选 cursor（非空不透明字符串），首页省略。翻页原样重传 community、domain、query、limit、detail 中原有字段并附上次 nextCursor。按名详情禁止 cursor。每页先重新鉴权，再校验游标绑定的身份、社区、规范化条件、响应模式、registryVersion、授权集合与翻页位置。失去社区授权按权限拒绝，游标无效、过期或绑定不符统一返回 INVALID_CURSOR，提示从首页重查。授权社区内无匹配返回空数组；按名查询未知、未授权或非发现项同样为空。允许按领域继续浏览。
- B 组检索直接返回完整定义。C 组默认 summary，含 name、domain、description、requiredInputs。仅按名且 detail 为 full 时返回单项完整定义，含摘要、readOnly、inputSchema、resultDescription、example。Schema 和示例从实际校验器及测试夹具生成。可单独试验唯一精确命中自动展开，不混入 C 组基线。
- 中英文回归集给出期望能力集合。「用户从哪里来」「哪些渠道带来流量」「Where are our visitors coming from?」应召回 sources。「流量」允许多项，「天气」应为空。留出未参与编写关键词的同义问法，单独报告召回率。

### run_query

```json
{
  "community": "xx",
  "name": "community_analysis_sources",
  "input": { "days": 7, "dimension": "CHANNEL" }
}
```

社区只出现一次。发现结果中的 inputSchema 去掉 community，执行时拒绝 input 内重复指定，服务端注入外层 community 后再执行完整校验。name 是已登记的业务查询名，按名称精确查表，未知、写入、仅显式入口均在发出业务请求前拒绝。禁止额外字段和原始文档。无需先调用 find_queries，命中名称不赋予权限。成功结果沿用原 handler 的投影和序列化。失败沿用现有工具错误出口，区分参数、授权、限流和上游失败，禁止回退到普通 GraphQL。

### 结果与 Feedback

run_query 保留业务结果原有字段和嵌套路径。每个可发现能力在 resultDescription 中声明集合路径、状态、续读方式和定位字段，并提供对应 resultSchema 及样本。sources 的 analysisTrendSources.status 为 ok 且 items 为空才表示成功无数据。领域返回 unavailable 时保留原因，不得视为空集合。支持 partial 的能力须标明缺失部分。未来分页能力返回 pageInfo.hasNextPage 和下一页参数，正文裁剪单列 truncated 与续读定位。权限拒绝、参数错误、限流、传输失败、结果校验失败走 isError，不伪造成功结果。

Feedback 开启且存在支持项时，run_query 顶层增加可选 intent。仅在解析到支持 Feedback 的能力后记录，禁止传给 GraphQL。不支持的能力带 intent 时拒绝。按业务能力和原调用身份签发 callRef，仅在原有成功条件满足时附加到响应顶层。签发失败不重放业务。find_queries 不签发。sources 不支持 Feedback，0C 另以 pages 测试配置验证正例、跨身份拒绝和关闭开关后的行为。

## 写入和未来的组合执行

```text
publish / delete / change visibility
  -> named tool -> explicit target + intent -> preview / confirmation if required
  -> fixed mutation -> current authorization + version check -> domain Command
  -> Receipt -> canonical result -> read back as intended reader
        |
        +-- uncertain outcome -> recover with same commandId
        +-- version conflict  -> reread before deciding
```

默认 MCP 工具目录只读。本地手动凭据可通过 [本地工单命令开关](../../../backend/mcp/README.md#本地工单命令) 验证显式 Command。托管 OAuth 写入需要单独的用户同意与委托，具有高风险的命令始终使用显式入口。普通写入是否需要独立的按需入口另行决策。显式工具让客户端能展示具体动作。需要确认的操作必须沿用业务确认机制，工具名或模型填写的布尔值不能替代确认。结果未知时不得换 commandId 自动重放。通用 run_query、批处理和未来沙箱均不接受写入。

Case 创建需要有效的 BodyBag。现有 Publisher 的操作清单只覆盖 Article、Docs 和 Comment，现有产品路由使用登录会话取得委托身份。Case 与 MCP 正文写入要补充明确的 Publisher 操作映射和 MCP 凭据委托。MCP 工具接收 Markdown，由 [Content Publisher](../../architecture/content-publisher.md) 生成正文、派生摘要及 HTML，再进入固定的领域命令。工单草稿与 Worker 创建沿用现有命令的后端内容来源，可先走本地手动凭据验收。

只有实测分页往返占主要成本时，再评估以下受控读取。先实现有限算子，逐步验证每步授权、页数、行数、耗时、返回字节上限与截断提示。某步失去授权立即停止。若未来需要沙箱，只向它提供注册表中已授权的只读调用接口，不提供凭据、网络或任意 GraphQL。

```text
list_articles -> bounded pages -> filter -> rank -> top 10 -> model
                       |             |        |
                       +-------------+--------+-- shared budget
```

## 实施顺序与验收

| 批次        | 交付与验证                                                                                                                  | 进入下一步的依据                                                          |
| ----------- | --------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------- |
| 0A 盘点     | 为候选动作逐项记录领域、权限、读写、投影、暴露方式和合并理由。用 SDK 采集 stdio、HTTP 的 tools/list，分别记录 Feedback 开关 | 保存工具名、序列化字节数、分词器版本和估算 tokens。未实现条目单列模拟数据 |
| 0B MCP 视图 | 消费 Phase 0 的固定绑定，分离注册视图和发现索引。保持现有五项对外合同不变                                                   | 重名、缺权限、枚举分支缺文档、写入标为 discoverable 均被测试检出          |
| 0C 隔离原型 | 先登记源站授权查询与观测合同，再按上文跑 sources 对照，覆盖两种传输                                                         | 同权限结果一致，撤权、跨社区、失效身份、非法维度和未知操作均按预期拒绝    |
| 0D 决策     | 在相同客户端版本、模型、授权、任务集和数据下，对比原生延迟加载与按需发现                                                    | 先报告再决定是否上线。原生加载已足够或任务成功率下降时保留显式入口        |
| 1A          | 显式枚举授权社区                                                                                                            | 不要求预知社区，仅身份授权返回空列表                                      |
| 1B          | 社区信息、公开文章列表与详情                                                                                                | 在授权社区按公开路径读回                                                  |
| 1C          | 评论、回复和独立公开 Ticket 入口                                                                                            | 分别验证父文章可见性和工单公开范围                                        |
| 1D          | search_content 单独接入                                                                                                     | 等待 Search 正式合同，不阻塞 1A 至 1C                                     |

1D 验收覆盖同一文章或 Doc 绑定到两个社区。分别使用仅授权其中一方的凭据，核对命中、路径、发布版本和读回结果。撤销绑定后旧索引不得继续显示该侧片段、计数或另一社区的路径。评论与回复也要通过正式索引和可见性验证。

### 1A 验收记录

`list_authorized_communities` 已加入默认显式清单。来源是当前 MCP 凭据的 Grant，返回 slug、标题和有效动作键。服务端复用 Passport 的凭据上限和实时 Scope 校验，按 slug 排序。仅身份授权返回空列表。测试覆盖伪造 userId、普通 GraphQL 路由、有权限但未授予该凭据的社区，以及同一凭据撤销 Grant 后的读回。保留 Grant 但撤去用户实时权限时也会移除该社区。

隔离环境的 HTTP 和 OAuth 验收通过。SQL 单次采样中，身份授权为 4 条，未读取社区 Passport。两条 Grant 为 7 条，其中全局 Passport 和社区管理事实各读取一次。样本为本地 fixture，未用于生产容量估算。

### 1B 显式公开内容

`get_community`、`list_articles`、`get_article` 由 Phoenix 导出三份固定文档。专用查询字段使用顶层 community 统一核对 Grant，避免社区目标分散到列表过滤或文章路径中。四种板块仍走现有 CMS 的公开分页和详情读入口。列表返回 Article Lite 摘要与共享分页信息，详情使用已加载的公开快照及 Markdown。即便凭据所属用户可以编辑，也按匿名公开 Scope 读取。

省略分页时沿用社区默认配置。显式分页使用 offset 或 cursor，单页上限 20，提供 configRevision 时由现有分页合同校验。未提供时从当前社区配置补齐。正文截断需要返回明确标志。未授予该凭据的社区、草稿、私有字段与任意 GraphQL 均不在开放范围。

隔离 Phoenix 与托管 OAuth 验收覆盖四种文章板块、跨社区拒绝、纯分析凭据拒绝、无公开编号的草稿及分页上限。默认 stdio 与 HTTP 列表只新增这三项。SQL 单次样本中，社区信息为 9 条，四种列表为 11 至 12 条，各自按页批量读取。详情为 19 至 20 条，沿用公开详情的关联加载，正文来自已定位的公开快照。样本请求耗时分别为约 14 ms、25 至 59 ms、7 至 84 ms。

### 合同、监控和配额

[合同生成器](../../../backend/mcp/test/generate-tools-contract.ts) 当前从同一 manifest 派生工具和监控合同。拆分后对外合同反映 SDK 实际入口，监控合同保留可识别的业务能力。同步更新 `跨端测试` 与 `请求样本`，逐个验证能力及每个受控分支产生的文档、变量和拒绝改名或投影变化的行为。不要只断言 run_query 已注册。

```text
call_id A -> find_queries -> permission lookup -> one discovery observation
call_id B -> run_query    -> sources           -> one business observation
                           |
                           +-> quota + policy + Insights by resolved capability
```

沿用 [Insights](insights.md) 的 call_id 关联。记录 entry_tool、capability、operation（固定 GraphQL 名）、exposure、result、耗时与允许的参数摘要。Phoenix 从固定文档识别操作，采集端按合同校验组合。发现调用不计业务使用量，记录匹配数量、是否空结果与详情次数。解析前失败不填能力名，未知名称用固定分类。禁止记录原始 query、正文、凭据或任意 input。按入口统计分发错误，按能力统计实际调用与失败。无命中不能推断用户目标，按能力计算召回仅用标注任务集。

### 独立配额

```text
entry limiter -> tools/list                   -> no Phoenix query
              -> find_queries (summary/full/page) -> discovery:credential_id
              -> run_query / direct               -> grant:id or credential:id
```

0C 为托管 HTTP 入口设计统一总量限制，覆盖协议请求和两类调用，按已验证的授权身份计数。此项是实验新增要求。stdio 与直连源站不依赖该限制。按[远程托管流程](remote-hosting.md)，tools/list 不请求委托。托管 find_queries 访问 Phoenix 也需查询委托，单列 Auth 发行次数与限流，验证委托耗尽时阻止下游调用。独立源站桶无法隔离 Auth 或入口总量耗尽的影响。源站按已验证的固定 Operation 选择计额类别，禁止客户端指定。扩展 [Policy](../../../backend/api/lib/groupher_server_web/mcp_graphql/policy.ex) 和 [Quota](../../../backend/api/lib/groupher_server_web/mcp_graphql/quota.ex)，权限查询每次只扣独立 discovery 桶一次，按凭据跨社区共享。实验初值每 UTC 分钟 30 次，可独立配置。业务桶沿用[现行规则](../authorization.md#源站共享额度)，默认 60 次。认证、固定文档和名单拒绝不扣源站额度。验证数据库桶类型约束、跨副本原子扣减与清理。限流返回 429 和剩余窗口秒数，计数不可用返回 503。分别测试仅源站发现桶耗尽仍可执行业务、发现成功但业务限流、入口耗尽两者均拒绝，以及两个并发 HTTP 客户端互不串用权限与结果。

### 如何判断值得上线

[0D 对照报告](discovery-benchmark.md)已记录真实托管协议样本和大目录模拟。真实模型与客户端工具搜索开关的复验见 [Codex 三组对照](model-discovery-benchmark.md)。

1. A 全显式、B 完整发现、C 分级发现，按客户端版本和原生延迟加载开关分层。使用相同模型、能力集合、授权、数据与任务。5 项跑真实基线和 sources 隔离变体，30、60、162 项用模拟目录压力测试，标注实际写入占比。A 组也执行相同合并和延期规则。
2. 固定概览、渠道来源、未授权社区三类回归。增加多轮任务「汇总近七天反馈，读讨论和评论，再核对公开工单」。未落地能力只用夹具。每组区分冷启动和同会话重复，预先固定重复次数和正确答案。
3. 报告首次选对能力比例、Top 3/5 召回、平均发现次数、空结果率、重复发现率、任务成功率、首轮可见和总输入 tokens、端到端 P50/P95。分组总源站请求数和各桶消耗分别除以成功任务数，计入失败与重试。无成功样本、不可观测或不适用标为未知或不适用。模拟与真实结果分表。
4. 授权、投影、计额和隔离必须全部正确。对照 A 比较同一任务集，成功率不能下降，每成功任务输入成本须降低，P95 和额度成本须满足实验前登记的场景预算。无预算或证据不足时只报告，继续显式注册。每成功任务输入成本 = 全部尝试的输入 tokens / 成功任务数，包含失败任务、重试、发现和详情请求。B、C 同时达标时优先该值较低者，耗时与额度各自独立验收。
5. 实施时在仓库根运行 `pnpm --filter @groupher/mcp-server test`，在 backend/api 的隔离测试库运行 `mix test test/groupher_server_web/mcp_manifest_contract_test.exs`。新增授权、监控和配额测试需独立覆盖上述负例，按[验证指南](../../infra/tooling/validation.md)记录版本和结果。正式启用前同步更新现行指南和授权合同。
