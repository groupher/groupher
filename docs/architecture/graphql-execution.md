# GraphQL 执行入口与请求预算

运行时使用 Absinthe 1.14.2 和 absinthe_plug 1.6.1。OneOf 校验沿用原生阶段，并补充字面量及变量中的显式 null 规则。字段值来自未提供的变量时按省略处理。 [OneOf 校验](../../backend/api/lib/groupher_server_web/graphql/one_of_validation.ex)

| 路由            | 职责                                                                                          |
| --------------- | --------------------------------------------------------------------------------------------- |
| `/graphql`      | 浏览器 Cookie、普通 Bearer、SSR 和内部服务统一执行。浏览器 Cookie mutation 须通过 BrowserCsrf |
| `/graphiql`     | 由 Phoenix 渲染 Playground HTML，浏览器在同一主机请求 `/graphql`。POST 返回 405               |
| `/mcp/graphql`  | MCP 身份、单根操作与独立预算                                                                  |
| `/seed/graphql` | 开发环境的本地 Seed 专用身份与 Schema                                                         |

`/graphql` 先确定身份。Cookie 和匿名请求走普通 GraphQL，Cookie mutation 保留 CSRF 校验。服务 OAuth 和 SDK 用户 Bearer 独立验证，服务令牌的字段权限在 GraphQL 执行时判断。社区 Token 需要 Worker 来源证明，认证后记录 HTTP 用量，再按独立的操作限制、字段规则和复杂度预算执行。同时提供 Bearer 和 Cookie 时，只验证 Bearer。

Widget 通过 `/api/widget/graphql` 校验安装及站点来源。MCP 客户端仍使用独立协议入口。 [API 域名迁移](../migrations/graphql-api-domain.md)

浏览器 Cookie 请求使用 Absinthe.Plug 归一化的文档和 `operationName` 判定 mutation。普通 `/graphql` 只接收单个请求对象。JSON 数组以及含顶层 `_json` 或 `operations` 的请求在执行前返回 HTTP 400。匿名、Cookie 和普通 Bearer 的批量请求不执行 SQL。社区 API Token 沿用认证、计量及拒绝审计，随后返回批量格式错误。单文档多操作仍由 `operationName` 选择。外部客户端如使用批量格式，需改为逐次发送。 [批量请求检查](../../backend/api/lib/groupher_server_web/graphql/batch_guard.ex) · [请求实现](../../backend/api/lib/groupher_server_web/middleware/browser_csrf.ex) · [调用方清单](graphql-endpoint-inventory.md)

普通入口的单文档 Token 上限为 2048。基线中最高为 `Community` 的 310 Token。该上限在浏览器 CSRF 预解析和 Absinthe 执行阶段共用。Playground 的两种 Introspection 文档分别为 150 和 146 Token。 [共享预算](../../backend/api/lib/groupher_server_web/graphql/limits.ex) · [回放基线](roadmap/graphql-complexity-baseline.md)

## 复杂度预算

以下为历史预算基线。Public Contract V2 五个试点的 MCP 样本最高 61 分，对应 `TicketPageInternal` 的 `entries { id title }` 选集。API 样本最高 40 分。实际请求按当前选集计算。

| 入口      | 迁移前最高分 | 迁移后最高分 |   上限 |  余量 |
| --------- | -----------: | -----------: | -----: | ----: |
| 普通      |        8,921 |       26,821 | 36,000 | 9,179 |
| API Token |           40 |           40 |  3,000 | 2,960 |
| MCP       |           16 |           16 |  3,000 | 2,984 |

普通入口的正式调用基线峰值来自 `TicketKanbanInternal` 的三列选集。Dash SSR 和浏览器按平台默认值请求 20 条，后续翻页使用单列查询。预算在该峰值上保留约 34% 余量。单列与三列样本各执行 17 条 SQL，分页成本使用统一公式。API Token 和 MCP 的最高成本分别来自 `AnalysisTrendsOverview` 和 `McpAnalysisTrendPages`，保留原有上限。 [计分与 SQL 对照](roadmap/graphql-complexity-baseline.md)

API Token 已认证的请求若同时超过复杂度和缺少字段权限，会先返回复杂度错误，字段授权和字段审计不会执行。MCP 先核验凭据和根字段，随后执行 GraphQL 原生校验、复杂度分析和公开选集准入。

大页边界回放的最高通过分数为 35,690，来自 `PagedComments` 的 89 条请求。评论 90 条、内部 Ticket 列表和搜索 81 条、内部 Kanban 三列 27 条已分别超出预算。评论同时覆盖 Offset 和 Cursor。当前正式调用分别使用平台默认值或调用方固定的 20 条；经核对实际请求 100 条的 Timeline 和人员候选操作均通过。对仓库外自定义大页调用的发布验收继续待确认。 [调用范围与边界实测](roadmap/graphql-complexity-baseline.md#独立评审修复与验收)

## 开发维护

- **新增分页字段**。通过 `pagi()` 声明 `PagiInput` 和成本回调。缺省页大小沿用执行方的平台默认值。字段有独立策略时，用 `pagi/1` 绑定已有的静态默认值，省略整个输入和省略分支大小语义不同时用 `pagi/2` 分别传入。凭据列表的独立 `OffsetPagiInput` 通过 `PagiCost.for_offset/1` 复用 Auth 的页大小规则。运行编译后分页覆盖检查，并用原生回放验证支持的分页模式、零成本选集和嵌套计分。 [分页声明](../../backend/api/lib/groupher_server_web/schema/helper/queries.ex) · [成本实现](../../backend/api/lib/groupher_server_web/graphql/pagi_cost.ex) · [分页合同](pagination.md)
- **调整客户端或 SSR 查询**。沿真实请求核对操作选集、分页模式、页大小和 revision。SSR 与浏览器复用分页变量构造。在回放中保留实际调用的代表性输入，覆盖适用的非默认配置与 Cursor。 [共享构造](../../frontend/core/lib/pagination/params.ts) · [样本采集器](../../contracts/graphql/scripts/graphql-complexity.mjs)
- **维护回放清单**。新增或迁移内部服务操作时，按真实来源和操作名更新 [required-internal-operations.json](../../contracts/graphql/fixtures/required-internal-operations.json)。实际大页成功请求、零子成本场景与 SSR Cursor 更新 [required-pagination-samples.json](../../contracts/graphql/fixtures/required-pagination-samples.json)。受预算影响的通过点与拒绝点更新 [pagination-budget-boundaries.json](../../contracts/graphql/fixtures/pagination-budget-boundaries.json)。清单里的预期以真实输入和原生预算结果为依据。
- **开放 API 或 MCP 操作**。新增公开根字段时，验证实际选集、缺权、复杂度和凭据来源，核对[公开合同](../migrations/public-contract-v2.md)中的渠道范围。
- **调整预算**。对照真实调用峰值和边界通过峰值，记录各入口的余量、Token 分布、原生拒绝及拒绝前的业务副作用。用代表性 HTTP 请求与 SQL 记录校验成本判断，涉及外部调用时在发布前核验实际流量。 [实测基线](roadmap/graphql-complexity-baseline.md) · [验证矩阵](../infra/tooling/validation.md#graphql-验收矩阵)

## 验证与切换

在仓库根目录执行 `pnpm check:graphql-endpoints`、`pnpm check:graphql-complexity`。在 `backend/api` 执行 `mix graphql.check_pagi_complexity`，从已编译 Schema 检查所有公开 `PagiInput` 和 `OffsetPagiInput` 参数的回调。回放使用同一 Schema 和原生计分与预算阶段，在 Resolver 之前停止。边界样本只有在原生复杂度阶段拒绝且未超过 Token 上限时才通过预期拒绝检查。GraphQL Contract CI 执行这三项检查。 [合同 CI](../../.github/workflows/graphql-contract.yml) · [分页合同](pagination.md)

生产入口已完成直接切换。后续发布逐环境核对活跃消费者的执行地址与身份，实测普通入口、IDE 及独立凭据入口，然后记录实际响应与 Worker 绑定。预算变更前复跑合法操作、真实 IDE 查询与 API/MCP 的真实调用。 [生产入口切换记录](graphql-endpoint-inventory.md#生产入口切换记录) · [冻结方案](roadmap/graphql-execution-and-pagination-cost.md)

预算误拒可单独回滚预算提交，计分错误需要同步回滚计分和依赖该分数的预算。Absinthe 回滚应同时回滚对应的 OneOf 和 SDL，再重跑回放与生成合同。
