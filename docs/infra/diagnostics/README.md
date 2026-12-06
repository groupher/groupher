# Diagnostics

> 状态：current

领域错误由 ErrorCat 构造，HTTP 和 GraphQL 边界转换为对外响应。站点服务监控由 Status Worker 承担。修改错误协议或服务探测时，分别从对应入口验证。 [Catalog 声明与运行时 API](error-catalog.md) · [领域错误](../../architecture/error-cat.md) · [错误目录测试](../../../backend/api/test/groupher_server/error_cat_test.exs) · [Status Worker](../../../ops/status/README.md) · [探测目标定义](../../../ops/status/src/probes.ts) · [探测测试](../../../ops/status/src/status.test.ts)

[演进记录索引](roadmap/README.md)

## HTTP 请求日志

Endpoint 的 RequestLogger 为每次 HTTP 请求生成 `http_request_id`，响应头 `x-request-id`、conn assigns、Logger metadata 和 GraphQL context 共用该值。客户端入站同名头会先清除。Console formatter 使用 `:default_formatter`，所有环境保留 `$metadata`。

FrontDesk 成功解析社区后绑定 `community_id`。Schema 在根字段开始及结束清理社区字段，避免同一 operation 的多个社区串用日志归属。异步工作仍需从持久化输入恢复字段。

修改入口时运行 [请求日志测试](../../../backend/api/test/groupher_server_web/request_logger_test.exs)，核对生产格式下的请求起始与完成行、响应头及 assigns，并验证根字段清理仍保留请求 ID。
