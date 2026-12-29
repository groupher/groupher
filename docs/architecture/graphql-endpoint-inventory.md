# GraphQL 执行入口盘点

本清单基于 `dev@bce3bbf10` 的仓库配置和客户端源码。用 `pnpm report:graphql-endpoints` 复核当前 checkout 的文件、行号、应用、用途、入口和迁移状态。扫描器跳过源码中的模块导入路径，在同一行分别记录每个命中的请求入口。工具只输出匹配位置、已知路径及变量名，省略部署变量的值。基线报告定位 141 处待迁移记录，其中一处是 Phoenix 的旧 IDE 转发 scope，未分类为零。方案与发布顺序见 [执行入口与分页成本治理](roadmap/graphql-execution-and-pagination-cost.md)。

## 配置与请求目标

| 调用方                                            | 地址解析                                                                                                                                                                                 | 迁移目标                                             | 身份与传输证据                                                              |
| ------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ---------------------------------------------------- | --------------------------------------------------------------------------- |
| 浏览器 Core、Community、Workspace、Apply、Landing | 同源路由常量；应用代理将上游 URL 的路径置为执行路径；Edge 按路由合同分流                                                                                                                 | 同源 `/graphql`；上游 Phoenix `/graphql`             | JSON 对象，每请求 1 个操作。应用代理或 Edge 保留浏览器合同与 GraphQL 头策略 |
| Core 服务端、Community/Workspace/Apply SSR        | `GRAPHQL_ENDPOINT` 覆盖应用默认值；Community/Workspace 开发 Cloudflare 绑定可覆盖，生产绑定到 API 域名；Apply 按阶段定义绑定                                                             | 绑定解析后的 Phoenix 主机加 `/graphql`               | JSON 对象，每请求 1 个操作。SSR 延用现有 Cookie 与 no-store                 |
| Landing                                           | 基线两个 dotenv 文件设置 `NEXT_PUBLIC_GRAPHQL_ENDPOINT`，应用无读取方；浏览器使用 Core 同源路由                                                                                          | 删除未使用变量，浏览器沿用 `/graphql`                | Core 客户端请求对象，每请求 1 个操作                                        |
| Auth、Assets Hub、Import、Press                   | `PHOENIX_GRAPHQL_ENDPOINT` 注入内部 URL。四个服务的生产配置指向正式 API 执行入口，本地由 Dev Hub 注入。Press 的生产地址由 [Worker 配置](../../backend/press/cloudflare.config.ts) 固定。 | Phoenix `/graphql`                                   | JSON 对象，每请求 1 个操作。沿用各服务 OAuth Bearer 的获取和传递            |
| 共享 SDK、正式 Seed 业务请求                      | 宿主给 SDK 提供 URL；Dev Hub 使用所属 Phoenix listener                                                                                                                                   | Phoenix `/graphql`                                   | JSON 对象，每请求 1 个操作；用户 Bearer                                     |
| Seed 本地账本和测试用户                           | Dev Hub 构建 URL 并限制管理的 loopback host                                                                                                                                              | `/seed/graphql`                                      | JSON 对象，每请求 1 个操作；本地专用凭据                                    |
| API Token、MCP                                    | 路由及 MCP 上游绑定                                                                                                                                                                      | `/api/graphql`、`/mcp/graphql`                       | API 使用独立 Token，MCP 经认证服务发出固定操作                              |
| Dev Hub 正常与隔离环境、网关                      | `service-endpoints.ts` 提供默认 listener 及 GraphQL URL；隔离环境改写 loopback 端口和本地域名；`API_SITE` 提供网关上游                                                                   | 保留环境对应的 listener，普通执行路径改为 `/graphql` | Edge 与 Dev Gateway 维持原请求头过滤、产品路由和 API Token 分流             |
| Mock、E2E、GraphQL 和性能测试                     | Mock 与 Playwright 通过 `MOCK_GRAPHQL_PATH` 对齐；独立 E2E 和性能 fixture 对准各自服务                                                                                                   | Mock 默认及 E2E、性能用例改为 `/graphql`             | fixture 单次执行发送 JSON 对象或 Phoenix 测试 conn 参数                     |
| Playground                                        | Phoenix API 主机提供页面，主机同时提供同源 `/graphql`                                                                                                                                    | IDE 页面入口保留，执行走同源 `/graphql`              | 页面加载 schema 及用户查询各自发出单操作请求                                |

请求发送位置可从 [Core 浏览器客户端](../../frontend/core/lib/graphql/client.ts)、[Community SSR](../../frontend/community/src/server/graphql.ts)、[Workspace SSR](../../frontend/workspace/src/server/graphql.ts)、[Apply SSR](../../frontend/apply/src/server/graphql.ts)、[Auth](../../backend/auth/src/auth.ts)、[Assets Hub](../../backend/assets-hub/src/phoenix.ts)、[Import](../../backend/import/src/lib/groupherGraphql.ts)、[Press](../../backend/press/src/origin.ts)、[SDK](../../backend/api/sdk/src/graphql.ts) 和 [Seed](../../local/dev-hub/src/server/seed/graphql.ts) 复核。

## HTTP Batch 与生产待验项

识别传输对象时，JSON 数组（包括只含 1 个元素的数组）及批量包装项均作为 HTTP Batch 核对。上述应用、SSR、SDK 和内部服务均构造单个 GraphQL 请求对象。源码搜索也未发现 batching transport 的调用方。单文档含多个操作且通过 `operationName` 选择其中一个、单操作选择多个字段，以及服务端 Dataloader，均按单操作请求处理。

仓库内未检出 HTTP Batch 消费者。代理能够转发仓库外客户端的请求体，外部调用形状和旧入口的实际流量仍待核实。普通 `/graphql` 在执行前拒绝批量格式并返回 HTTP 400。发布时核对外部调用方，使用数组或批量包装的客户端需拆分为单次请求。流量证据只记录 HTTP 方法、入口、传输形状和操作数。

## 生产入口切换记录

2026-12-16，[PR #642](https://github.com/groupher/groupher/pull/642) 发布后，Fly API v248 将普通请求执行切换至 `/graphql`，原入口提供 Playground HTML。线上探测确认普通查询可执行，Playground 的 POST 返回 405。

Community、Workspace、Apply 和 Assets Hub 随合入发布。Auth、Import 和 Press 在 API 发布约五分钟后完成直接切换。复核时，七个 Worker 的活跃版本均有 100% 流量指向 `/graphql`。这段切换窗口的旧入口实际请求量未测。各产品的独立业务流程验收另行记录。
