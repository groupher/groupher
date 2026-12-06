# Diagnostics

> 状态：current

领域错误由 ErrorCat 构造，HTTP 和 GraphQL 边界转换为对外响应。站点服务监控由 Status Worker 承担。修改错误协议或服务探测时，分别从对应入口验证。 [Catalog 声明与运行时 API](error-catalog.md) · [领域错误](../../architecture/error-cat.md) · [错误目录测试](../../../backend/api/test/groupher_server/error_cat_test.exs) · [Status Worker](../../../ops/status/README.md) · [探测目标定义](../../../ops/status/src/probes.ts) · [探测测试](../../../ops/status/src/status.test.ts)

[演进记录索引](roadmap/README.md)

## HTTP 请求日志

Endpoint 的 RequestLogger 为每次 HTTP 请求生成 `http_request_id`，响应头 `x-request-id`、conn assigns、Logger metadata 和 GraphQL context 共用该值。客户端入站同名头会先清除。Console formatter 使用 `:default_formatter`，所有环境保留 `$metadata`。

FrontDesk 成功解析社区后绑定 `community_id`。Schema 在根字段开始及结束清理社区字段，避免同一 operation 的多个社区串用日志归属。异步工作仍需从持久化输入恢复字段。

修改入口时运行 [请求日志测试](../../../backend/api/test/groupher_server_web/request_logger_test.exs)，核对生产格式下的请求起始与完成行、响应头及 assigns，并验证根字段清理仍保留请求 ID。

## 社区日志查询

Dash 的 `/$community/logs` 页面以社区 slug 选择目标，以 login 精确筛选用户。基础读取使用 `logger.read`，按用户检索另需 `logger.user.read`。查询分别经过会话、Passport 和 FrontDesk，领域入口复核 scope 与 actor、社区的一致性。

`pagedCommunityLogs`、`communityLogStats` 和 `communityLog` 共用维度筛选。概览与列表选区独立，列表使用时间和事件 ID 的游标。URL 保存筛选与游标；切换社区重置。事件写入和回放保留稳定 ID，完成关联通过输入同时约束用户和 Ticket。

[日志能力入口](../../../backend/api/lib/groupher_server/cms/logger.ex) · [读取实现](../../../backend/api/lib/groupher_server/cms/logger/workflow.ex) · [页面](../../../frontend/core/unit/DsbThread/Logger/index.tsx) · [GraphQL 验收](../../../backend/api/test/groupher_server_web/query/cms/community_logger_test.exs)

当前日志事件、关联表及读取审计位于 `cms` schema。保留期由 `:logger_retention_days` 配置，当前默认 30 天，Oban 每日调用有界清理任务，余项通过 snooze 继续。Ticket feedback 的写入接线等待其时间线代码提交后集成，端到端验收包含该待实施路径。
