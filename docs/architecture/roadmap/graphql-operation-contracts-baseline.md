# GraphQL 操作合同 P0.1 基线

基线为 `48a907c69`。范围为 [Phase 0](graphql-operation-contracts.md) 的 MCP 现有查询、浏览器写入试点及 Widget 复用对照。

| MCP Tool                    | 固定 Operation            | 根字段                 | 附加输入        | Feedback |
| --------------------------- | ------------------------- | ---------------------- | --------------- | -------- |
| current_user                | CurrentUser               | sessionState           | 无              | 否       |
| community_analysis_overview | McpAnalysisTrendsOverview | analysisTrendsOverview | days            | 是       |
| community_analysis_pages    | McpAnalysisTrendPages     | analysisTrendPages     | days、dimension | 是       |
| community_analysis_sources  | McpAnalysisTrendSources   | analysisTrendSources   | days、dimension | 否       |
| community_analysis_traffic  | McpAnalysisTrendTraffic   | analysisTrendTraffic   | days            | 否       |

四项分析均要求 community，凭据范围、Grant 和当前用户权限以[现行授权合同](../../mcp/authorization.md)为准。days 省略时默认 7，只接受 1 至 90 的整数。页面与来源维度使用不同枚举。current_user 返回扁平的 login。

| 渠道   | 操作与选集归属                                                                                                                                                    | 权限                          | 现有产物或验证                                                                                           |
| ------ | ----------------------------------------------------------------------------------------------------------------------------------------------------------------- | ----------------------------- | -------------------------------------------------------------------------------------------------------- |
| MCP    | [TS manifest](../../../backend/mcp/src/manifest.ts) 与 [Phoenix 允许清单](../../../backend/api/lib/groupher_server_web/mcp_graphql/operation.ex) 分别持有固定请求 | 有效凭据及分析授权            | [跨端样本测试](../../../backend/api/test/groupher_server_web/mcp_manifest_contract_test.exs)覆盖五项登记 |
| 浏览器 | [CreateTicketFromPost](../../../frontend/core/schemas/pages/ticket.ts) 引用共享 TicketFields                                                                      | 登录、ticket.create、社区校验 | [Codegen](../../../codegen.ts) 生成类型                                                                  |
| Widget | [Phoenix 注册表](../../../backend/api/lib/groupher_server_web/widget/operations.ex) 持有 Bootstrap 和 Post、Kanban、Changelog、Doc 四个视图的固定选集             | 安装 ID、来源和启用视图       | 客户端传操作 ID 与空变量                                                                                 |

MCP 生成器输出工具 JSON 与 Phoenix 监控 JSON。工具 JSON 由 Workspace 的 Tools 和 Feedback 消费。监控 JSON 由 Monitor.Call 编译期读取，监控合同测试从应用 priv 目录读取。目录迁移应同步更新生成器、消费者和 MCP README。

MCP 与 Widget 的文档持有方及各渠道的投影属于有意差异。五项 MCP 操作在现有跨端样本中均已登记。SDL 无法独立表达 days 的整数范围和拒绝显式 null、当前会话有效性、login 扁平映射、分析状态分支或 Feedback。P0.2 应分别记录这些约束和映射的引用，再用独立样本验证生成请求与现有行为等价。

## P0.2 与 P0.3 的隔离验收

Dev Hub secondary `mcp-design` 的独立测试库已完成 933 条迁移，最高版本为 `20261226013100`。数据库为本机 PostgreSQL 14.23。验收从真实 Phoenix 路由进入，数据来自测试 fixture。

- P0.2 的 MCP manifest 合同与固定操作测试通过 7 项。流量来源查询在有效 Grant 与用户权限下返回结果。保留同一凭据和原 Grant，撤销用户权限后，源站返回字段错误并记录 `passport_denied`。身份查询仍成功。
- P0.3 的浏览器请求由 Codegen 的完整文档打印，包含共享片段。首次创建成功，同一 commandId 重试返回同一工单。跨社区来源和匿名请求均失败，MCP 返回 403。生成的操作请求与原有 Codegen 产物一致。

开启 `GRAPHQL_CONTRACT_SQL_EVIDENCE=1` 后，两个定向 Phoenix 测试同轮通过。下表为每场景一次采样，SQL 时间为当前请求进程的 Repo telemetry 总耗时。

| 场景                     | SQL 条数 | SQL 总耗时 |  请求耗时 |
| ------------------------ | -------: | ---------: | --------: |
| 流量来源有权             |        9 |   16.15 ms |  65.34 ms |
| 保留 Grant，用户权限撤销 |        7 |    3.23 ms |   7.43 ms |
| 工单首次创建             |       92 |   93.93 ms | 383.08 ms |
| 同一 commandId 重试      |       41 |   41.67 ms | 103.60 ms |

分析两条路径均读取凭据、Grant 对应社区及实时权限，并各计一次源站额度、写一次授权事件。拒绝路径在业务读取前终止。工单回放保留 Receipt 查询和现有详情投影读取。样本未覆盖外部分析供应商、后台进程或生产负载。

## P0.4 合同迁移与持续检查

工具合同已迁至 `packages/contracts/mcp/tools.contract.json`，内容与迁移前字节一致。MCP 生成器、Workspace Tools 和 Feedback 均使用新路径。Phoenix 监控合同仍由应用 priv 目录加载。

后端 CI 第一分区执行两项 Phoenix 导出的只读检查，MCP 测试入口继续核对工具和监控 JSON。已在本地验证工具 JSON、MCP 绑定和浏览器操作任一生成物漂移时，对应检查会失败且保持文件内容原样。仓库工作树中无旧工具合同路径引用。
