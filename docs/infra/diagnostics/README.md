# Diagnostics

> 状态：current

领域错误由 ErrorCat 构造，HTTP 和 GraphQL 边界转换为对外响应。站点服务监控由 Status Worker 承担。修改错误协议或服务探测时，分别从对应入口验证。 [Catalog 声明与运行时 API](error-catalog.md) · [领域错误](../../architecture/error-cat.md) · [错误目录测试](../../../backend/api/test/groupher_server/error_cat_test.exs) · [Status Worker](../../../ops/status/README.md) · [探测目标定义](../../../ops/status/src/probes.ts) · [探测测试](../../../ops/status/src/status.test.ts)

[演进记录索引](roadmap/README.md)
