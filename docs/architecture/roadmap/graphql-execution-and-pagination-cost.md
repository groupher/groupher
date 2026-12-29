# GraphQL 执行入口与分页成本治理

> 状态：planned。2026-12-16 方案 A 经[第二轮评审](codex://threads/01a27d1f-1c03-7292-b325-4a6f830382c8)后冻结。基线为 `dev@bce3bbf10`，以下批次均待实施。当前入口见[架构索引](../README.md)和[分页合同](../pagination.md)。

## 冻结范围

本版固定执行入口职责、统一分页声明、Absinthe 原生加权计分、批次依赖和验收标准。冻结的是实施方案，所有验收仍待执行。若编译、行为测试、操作回放或 SQL 实测推翻设计假设，记录证据、影响批次和调整理由后再修订。

B1 收集 HTTP Batch 使用证据，F1 确定请求格式和 Token 上限。D/E 验证分页缺省值及 Kanban 是否需要特例，F2 根据回放确定普通入口预算。这些参数按各批次的验证结果决定。

## 为什么一起做

[旧 PR #612](https://github.com/groupher/groupher/pull/612) 已关闭。它将 IDE 升级、路由切换、请求限制和业务查询优化放在一起。此后浏览器、API Token 和 MCP 已拆分入口。保留旧 PR 的测试场景作为参考，按当前路由和 Schema 重新测量。

普通请求仍能通过两个地址执行。例如 [Community SSR 的部署配置](../../../frontend/community/cloudflare.config.ts) 仍指向 `/graphiql`。只在 `/graphql` 启用预算，会漏掉这些调用。先迁移消费者，再收回 IDE 的执行能力，最后在统一入口启用限制。

一页 1 条和 100 条可以使用完全相同的字段树。已有 Pagi 限制单页大小，但嵌套列表会放大总读取量。用 Absinthe 在执行 Resolver 前估算整条操作的成本。静态分数不能换算成 SQL 次数、耗时或内存。

### 路由边界

以 [Phoenix Router](../../../backend/api/lib/groupher_server_web/router.ex)、[共享路由合同](../../../packages/route-contract/src/index.ts) 和 [Edge 转发](../../../infra/edge-router/src/index.ts) 为准。

| 入口                           | 基线                               | 目标与回归要求                                                           |
| ------------------------------ | ---------------------------------- | ------------------------------------------------------------------------ |
| `/graphql`                     | 普通执行，未显式启用复杂度         | 浏览器、SSR、普通服务请求统一在此执行。保留身份、CSRF、OneOf 和 no-store |
| `/graphiql`                    | Playground 同时接受执行请求        | 仅 GET 页面，IDE 向 `/graphql` 发请求                                    |
| `/api/graphql`、`/mcp/graphql` | CredentialGraphQL 各有 3000 分上限 | 保留凭据隔离、权限和现有限流语义，分别回放新分数                         |
| `/seed/graphql`                | 本地 Seed 专用                     | 保留专用路径，验证普通请求与本地 Seed 的分流                             |

本轮不升级 GraphiQL 6，不重构 CSRF、Edge 限流、套餐配额、CMS 查询或分页产品配置。无旧执行路径别名或转发兼容层。

## 方案 A 的实现约定

### 谁负责什么

1. [PagiInput](../../../backend/api/lib/groupher_server_web/schema/cms/cms_metrics.ex) 继续通过 OneOf 表达 offset 或 cursor。[Pagi.Params](../../../backend/api/lib/groupher_server/pagi/params.ex) 与 [Pagi.Config](../../../backend/api/lib/groupher_server/pagi/config.ex) 负责实际默认值、范围、位置和 revision。成本函数不替代业务校验，不读取数据库。
2. 在 [Schema Helper](../../../backend/api/lib/groupher_server_web/schema/helper/queries.ex) 中复用现有宏组织方式。拟用 `pagi()` 同时声明 `arg(:pagi, :pagi_input)` 和原生 `complexity` 回调。普通字段、生成列表的宏和嵌套对象均调用同一声明。保留描述、参数可空性、middleware 和 resolver 顺序。
3. 拟新增 `GroupherServerWeb.GraphQL.PagiCost.calculate/2`。二参数回调只接收已解析的参数和子字段成本总和，无法自行识别字段。优先使用统一缺省策略，返回非负整数。由 [Absinthe 原生分析器](https://hexdocs.pm/absinthe/complexity-analysis.html) 处理变量、字段树、fragment 和总分检查。沿用 OneOfValidation pipeline，不再自行展开 AST，也不维护第二套分页分数。
4. 各入口设置自身的 `analyze_complexity` 和 `max_complexity`。报告和运行时共用已编译 Schema 与预算定义。Token 数由 Absinthe 解析器限制，HTTP Batch 是否开放按 F1 的调用证据决定。

### 评审后的决策

[独立评审](codex://threads/01a27d1f-1c03-7292-b325-4a6f830382c8) 建议保留方案 A，修改后实施。以下结论来自基线源码检查，尚未运行候选版本。两个 P0 各自约束对应的变更。

- **升级前验证 OneOf。** 项目替换了官方校验阶段，新版变量节点有变化。A 必须先证明变量和字面量的校验语义一致。
- **启用请求限制前统一请求识别。** BrowserCsrf 和 Absinthe.Plug 处理批量参数的方式不同。F1 必须证明经过身份与 CSRF 判断的操作和实际执行的操作一致。尚未通过真实请求确认影响范围。

### 计分样例与边界

拟用 `1 + 页大小 × 子字段成本`。这是整个分页字段的估算，连同 pageInfo 等固定元数据也会一起放大。报告需单列仅请求元数据及缺省大小的操作，评估高估程度。

| 输入                          |             估算页大小 | 子字段成本为 5 时 |
| ----------------------------- | ---------------------: | ----------------: |
| `offset: {page: 2, size: 20}` |                     20 |               101 |
| `cursor: {first: 20}`         |                     20 |               101 |
| 缺省，执行路径可证明默认取 20 |                     20 |               101 |
| 缺省，执行前无法确定默认值    | 平台硬上限，基线为 100 |               501 |

显式合法大小优先。分别核对未传 pagi、显式 null、缺失 size / first 的实际执行路径。先验证各调用方能否共用 Pagi 默认值（常规为 20）。仅当证实存在差异时，由字段声明处将已有的静态默认值绑定到原生回调，复用同一纯计分逻辑。用相同缺省输入验证不同字段分别采用预期值，不增加字段注册表。无法确定时使用 `Pagi.platform_hard_max()`。不得为了估分读取社区配置或复制默认值表。非法形状、零和负数不得导致崩溃或负分，保留 OneOf 与范围校验，测试错误返回顺序。E 同时回放按 20 和 100 估算的差异，记录每类缺省输入最终采用的规则。

[Ticket 列表](../../../backend/api/lib/groupher_server_web/schema/cms/cms_queries.ex) 和 [Ticket.activity](../../../backend/api/lib/groupher_server_web/schema/cms/spec.ex) 的旧回调都只读 offset。两条[业务查询](../../../backend/api/lib/groupher_server/cms/tickets/query.ex)也只支持 offset。用它们验证原有行为与嵌套乘算，另选一个真实支持两种模式的列表验证 cursor。内层大小 10、子成本 2 时贡献 21，外层大小 20 时该分支贡献 420，其余字段由 Absinthe 汇总。

Kanban 按 todo、wip、done 分别分页。即便只请求一列也可能读取三列。单列与三列分别测量，先不增加 multiplier 配置。只有实测表明统一规则明显低估时，才评估单字段原生回调。对重复选择、fragment 和条件指令记录框架实际计分，不另写分析器追求与执行字段数完全一致。

### 共享 Schema 的发布约束

字段回调对所有启用分析的入口生效。即使普通路由尚未启用限制，合入 Helper 迁移也可能立即影响 API/MCP。先在候选版本离线对照，再决定是否发布。旧 PR 的 500、500000、20000 Token、10 个批操作仅供比较。新方案只设一个加权操作分数，不能沿用旧双预算的量纲。

每个入口记录基线最高分、候选最高分、对应操作、输入场景、拟定预算、余量和理由。API/MCP 先用现有 3000 回放。若合法操作超限，逐项确认缺省估算、选择集和实际 SQL，再决定优化请求或调整对应预算。未经确认不直接提高阈值，不发布会误拒已有合法操作的版本。仓库外调用覆盖情况单列。

基线`开放 API 字段`与 `MCP 固定操作`经评审未发现直接使用 PagiInput。D 重新枚举可达选择集，覆盖所有开放根字段与五个 MCP 操作，分别记录合法、权限不足、超预算和同时触发两项拒绝的结果。没有回放反证时两入口维持 3000。

## 分批实施与验收

| 批次 | 前置条件                                        | 交付物                                     |
| ---- | ----------------------------------------------- | ------------------------------------------ |
| A    | 独立推进                                        | Absinthe 升级与 OneOf 行为对照             |
| B    | 不依赖 A                                        | 普通调用方清单、迁移和 HTTP Batch 使用证据 |
| C    | B，发布前确认外部调用已切换                     | 仅渲染 HTML 的 IDE                         |
| D    | 锁定分析版本，版本变化后刷新基线                | 确定性操作样本和原生分数                   |
| E    | D 后可试点，合入前须通过 A 并刷新 D 和 SDL 基线 | 分页声明迁移、覆盖测试及分入口回放         |
| F1   | B1 后可测，C 关闭旧执行入口后方可发布           | HTTP 请求合同和 Token 边界                 |
| F2   | E、F1，目标依赖版本通过兼容性验证               | 普通操作预算                               |
| G    | 上述交付齐备                                    | CI 整合与发布证据                          |

批次字母标识交付单元，实施与发布顺序以依赖表为准。HTTP Batch 指一次 HTTP 请求携带多个独立操作。每批记录 SHA、变更范围、检查命令、结果和未覆盖项。先报告后强制，负例检查随对应批次接入。下文新增脚本均为拟议接口。

### Batch A · 独立升级与 OneOf 兼容性

- 范围：核对 [Mix 约束](../../../backend/api/mix.exs) 和 [锁文件](../../../backend/api/mix.lock)。基线 1.12.0，评估时[最新稳定版 1.14.2](https://hex.pm/packages/absinthe/1.14.2)。只更新 Absinthe 及必要依赖，保留 absinthe_plug 1.6.1。原生计分在 1.12.0 已可用。

[项目 OneOfValidation](../../../backend/api/lib/groupher_server_web/graphql/one_of_validation.ex) 通过 Pipeline.replace 替换官方阶段，当前只处理 Input.Object。[1.14.2 官方阶段](https://github.com/absinthe-graphql/absinthe/blob/v1.14.2/lib/absinthe/phase/document/validation/one_of_directive.ex) 还处理 Input.Coerced。先在旧版固化行为，再在新版运行同一组测试。优先保留官方阶段，仅补项目特有规则。若无法满足合同，再最小化适配现有替换阶段。

- [ ] 合法 offset、cursor、整个 PagiInput 变量与字面量结果一致。覆盖省略可选变量、嵌套 OneOf、同一变量重复使用与非分页 OneOf。
- [ ] 空对象、两个分支同时提供、唯一分支为 null、合法分支加另一显式 null 均按当前合同拒绝。核对错误路径、数量和零业务执行。
- [ ] 审查 SDL 默认值渲染差异，验证变量转换、fragment、Introspection、两个 Ticket 原有分数和凭据错误格式。未解释差异阻止升级合入，B、C 可继续。

### Batch B · 先列清单，再迁移消费者

#### B1 仅报告

- 范围：新增 `pnpm report:graphql-endpoints`。从[共享地址](../../../packages/contracts/src/endpoint.ts)追到配置覆盖和实际请求。输出路径、所属应用、用途、目标入口和迁移状态。区分执行、IDE、测试、Mock、Seed、文档和外部配置。
- 验收：用真实默认值、环境变量、IDE 地址和历史文档作为正反例。报告可复现，未分类项可定位，遗留项暂不阻断 CI。无运行时变化。

额外检查 SSR、SDK、Worker、前端客户端和仓库外正式调用方是否发送 HTTP Batch。记录证据来源、请求格式、调用方和未知项。单操作多字段、文档内通过 operationName 选择一个操作、服务端 Dataloader 均不计为 HTTP Batch。仓库内未检出不能证明外部没有使用。

- [ ] 按环境检查 `GRAPHQL_ENDPOINT`、`PHOENIX_GRAPHQL_ENDPOINT`、[Landing 的 NEXT_PUBLIC_GRAPHQL_ENDPOINT](../../../frontend/landing/.env.development)、[Mock 的 MOCK_GRAPHQL_PATH](../../../frontend/mock-server/src/index.js) 和 [E2E 覆盖值](../../../frontend/e2e/global-setup.ts)。区分默认值与实际目标，记录用途和覆盖来源，不记录密钥。

#### B2 迁移

- 范围：共享常量和前端 Core，Community、Dash、Apply、Landing，Auth、Assets Hub、Import、Press，以及后端测试 helper、Dev Hub、E2E、Mock 和性能脚本。核对 [Seed 分流](../../../local/dev-hub/src/server/seed/graphql.ts)、网关及 Cloudflare 绑定。按 B1 清单迁移并复核各环境最终地址。
- 验收：仓库内普通执行旧地址和未分类项均为零。受影响包类型检查与专项测试通过。验证 Community `/home/xx` SSR、Dash 登录读写、Apply 和服务调用、Seed 与隔离测试。记录实际目标地址和身份结果。仓库外覆盖值另行确认。

### Batch C · IDE 仅返回 HTML

- 范围：用独立 HTML 响应提供现有 Playground，页面明确请求 `/graphql`。IDE 路由不进入 Absinthe 执行处理，单改 default_url 或限制 GET 均不足。启用 `pnpm check:graphql-endpoints`。
- 验收：GET 返回 HTML，带 query 的 GET 不在服务端执行操作，POST 返回 405。用 Resolver 调用计数或事件证明没有执行。浏览器确认 Schema 加载和查询均请求 `/graphql`。验证 CSRF、服务身份、no-store、API/MCP 隔离。
- 切换：先确认各环境新入口可用，再发布调用方并检查旧路径业务流量。确认外部配置已切换后再关闭旧执行能力。未确认时标记发布待验。
- 回滚：标记已迁移消费者的最低可回滚版本。优先保持调用方指向新入口。必须恢复旧消费者时，先回滚服务端到支持旧执行地址的版本并验证可用，再回滚消费者和绑定。演练两种顺序约束并记录版本。

### Batch D · 建立可复现的成本基线

- 范围：新增 `pnpm report:graphql-complexity`，从生成操作、静态客户端请求、SSR、内部服务、凭据入口和 IDE 收集样本。按入口、操作与变量场景去重。使用实际 Schema 分析，停止在 Resolver 前。
- 验收：输出来源、操作名、场景数、Token、加权分数、最高成本、无法分析项和原因。覆盖显式和缺省分页、变量、fragment、条件指令、别名、嵌套字段及 Introspection。保留基线供下一批复跑。分析不执行业务 SQL，单独在隔离环境实测代表性操作的 SQL 次数和耗时。

使用与 HTTP 等价的变量处理、operationName 和校验阶段，分析时不设业务拒绝上限。在复杂度分析完成后、Resolution 前读取选中操作的分数。验证 jump_phases 的错误分支，校验失败不得记为成功。Token 统计仅在离线工具中复用 Lexer，不为线上指标重复解析。

- [ ] 样本清单逐条标记来源、入口、操作名、变量场景及预期结果。覆盖默认与最大合法页、仅元数据、Ticket.activity、CommunityApplication.events、CommunityDocTreeTrashItem.pagedMembers、Kanban 单列与三列、多操作文档、SDK、实际 IDE 查询和凭据清单。
- [ ] 同 SHA 和输入结果稳定，区分去重操作与场景数、缺失样本与分析失败。必测项缺失或无法分析时不进入预算决策。抽样与 HTTP 实际分析分数对照。

### Batch E · 统一分页声明并对照计分

先迁移两个 Ticket，再迁移一个经业务测试确认同时支持 offset 和 cursor 的字段。试点通过后迁移生成宏、普通声明和其余嵌套字段。Ticket 仍拒绝不支持的 cursor，不借计分迁移扩大业务能力。

- 范围：以[生成 SDL](../../../backend/api/schema.graphql)为基线，共 59 个字段，根查询 56 个，另有 CommunityApplication.events、CommunityDocTreeTrashItem.pagedMembers 和 Ticket.activity。检查已编译 Schema，不能用源码行数代替字段数。
- 验收：逐项比对迁移前后字段名与 SDL。动态枚举全部 PagiInput 参数，确认每个字段绑定统一回调，遗漏为零。新增一个缺失回调的测试样本应被检出。对照 offset 与 cursor 同大小同分、缺省与非法值、嵌套放大、变量和字面量等价。回放 Batch D 全集，提交分入口预算表及 API/MCP 影响结论后才能合入。

D 完成即可试点。最终合入前，使用 A 验收通过的依赖版本重新生成 D 基线和迁移前 SDL，再与候选版本对照。移除两个旧回调，确保本批不改变公开合同。

- [ ] 合入前验证入口认证、MCP 固定操作校验和字段授权规则不变。Absinthe 在 Resolution 前检查复杂度，[API 字段授权与审计](../../../backend/api/lib/groupher_server_web/schema.ex)位于字段 middleware。对 D 的四类场景分别核对错误、审计记录和业务执行情况。双重拒绝时记录框架实际优先级，不为复现旧错误顺序新增授权预遍历。任何未解释的权限或审计回归均阻止合入和发布。

单独回滚声明和计分函数不影响路由。覆盖测试按已编译 Schema 动态枚举，59 只作为本次基线。

### Batch F1 · 请求格式与 Token

核对 [BrowserCsrf](../../../backend/api/lib/groupher_server_web/middleware/browser_csrf.ex) 预解析和 Absinthe.Plug 的参数归一化。按 B1 证据确定普通入口允许的请求形式。两阶段共享 Token 上限，保留 Cookie、服务认证、CORS、CSRF、凭据隔离与 no-store。

| 调用证据             | 决策与验收                                                                                                                                                                |
| -------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 已确认无正式批量调用 | 在执行前拒绝 HTTP Batch，包括单元素数组。验证正常单操作不受影响，不建设数量或累计预算机制                                                                                 |
| 已确认需要批量调用   | 固化支持的格式，逐项验证身份和 CSRF，限制操作数。测量最大数量与单操作预算乘积。若需要更低的整批上限，先验证可在任何 Resolver 前复用原生结果统一判定，否则暂缓放开相应规模 |
| 外部调用尚未确认     | 记录未知项，先完成请求识别一致性测试，暂不发布可能中断调用的格式变更                                                                                                      |

- [ ] B1 完成即可进行真实 HTTP 测试。覆盖普通查询、Mutation、operationName、多操作文档、数组解析后的 `_json`、`operations` 及 URL 与请求体参数并存或冲突。逐项标明支持或拒绝，歧义输入不得造成预检查与实际执行选择不同。
- [ ] 确认请求形状后先检查是否允许批量及数量上限，再逐项预解析和执行。用超数量且含无效单项的样本验证拒绝顺序。整批拒绝时零业务 Resolver、写入和事件。
- [ ] Token 及适用的数量限制分别验证上限减一、等于上限、超一。分别断言单操作错误与整批拒绝。单操作分数不能证明整批累计受限。

### Batch F2 · 普通入口启用加权预算

- [ ] 根据 D/E 记录和真实 SQL 对照选择普通入口预算，启用原生分析和上限。IDE 共用该预算，必须通过实际 Introspection。C 已关闭旧执行入口后方可发布。API/MCP 各按 3000 回放，复核 E 的权限与审计验收结果。
- [ ] 用最小测试 Schema 精确构造 N−1、N、N+1。前两者通过，超限返回约定错误且不执行业务 Resolver。真实样本无未解释误拒。同负载记录分析开销、SQL 次数和耗时。

### Batch G · 固化 CI 与发布验收

- 范围：接入 [GraphQL Contract CI](../../../.github/workflows/graphql-contract.yml)，覆盖 Schema、Helper、限制配置、收集脚本和消费者的触发路径。加入入口检查、编译后字段覆盖检查及 `pnpm check:graphql-complexity`。
- 验收：分别引入旧执行地址、漏声明字段和超预算操作作为失败用例。输出文件、字段或操作、入口、实际值和阈值。未解析样本逐项说明，不能计为通过。正常操作集全部通过。同步现行指南并回链本计划。

触发路径覆盖 backend/api、前端和服务消费者、共享 contracts 与 route-contract、Edge Router、Dev Hub、Mock、E2E 和工具配置。保持入口合同、编译后分页覆盖、合法操作回放三项核心检查。加入必测样本缺失和无法分析的失败用例。数据库性能数据作为发布证据，不设为每次合同 CI 的耗时门槛。

## 交付记录

按[验证矩阵](../../infra/tooling/validation.md)选择检查。关联 worktree 先核对本地依赖和缓存。应用验收遵循 [Dev Hub](../dev-hub-local-environment.md)，不擅自切换共享运行环境。

| 证据   | 需要记录                                                                                                                                                                                                                                                                                                                                                                                                             |
| ------ | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 后端   | 在 backend/api 执行 mix compile --warnings-as-errors、mix lint.style、mix lint.context、格式检查和专项 mix test。覆盖 [Pagi 参数](../../../backend/api/test/groupher_server/pagi/params_test.exs)、[凭据](../../../backend/api/test/groupher_server_web/credentials_test.exs)、[服务认证](../../../backend/api/test/groupher_server_web/context_service_auth_test.exs)及新增预算测试。最终版本在隔离数据库跑全量套件 |
| 客户端 | pnpm run contract:graphql、pnpm run contract:graphql:generated，按需 codegen，审查生成差异及受影响应用回归                                                                                                                                                                                                                                                                                                           |
| 运行时 | 版本、服务所属 checkout、入口、请求结果、SQL 次数与耗时、拒绝时的业务副作用检查。报告不得包含 Cookie、凭据、原始变量或正文                                                                                                                                                                                                                                                                                           |
| 发布   | 按环境记录外部地址核验、旧入口流量、IDE 请求目标、合法操作拒绝情况和回滚版本。代码合入、本地验收与生产切换分别记录                                                                                                                                                                                                                                                                                                   |

预算过低时只回滚 F2，格式或 Token 误拒时回滚 F1 对应限制，计分错误时一起回滚 E 及依赖该计分的预算。保留已完成的入口切换。IDE 页面故障只回滚页面，消费者遗漏按 C 的顺序处理。

升级回归时同步回滚 A 的依赖和 OneOf 适配。任何依赖版本变化（含回滚）均须重新验证 OneOf、刷新 SDL 与 D 基线，重跑 E/F 相关操作和预算边界。不得直接沿用其他版本的验收结果。

当前尚无实测预算、运行时或发布验收结论。
