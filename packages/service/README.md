# @groupher/service

Small runtime helpers for independently deployed Groupher Node services.

This package may depend on `@groupher/contracts` and browser-standard request
types. It should stay thin and backend-oriented. It must not depend on
`frontend/core`, Dashboard modules, Phoenix business code, or any product
workflow implementation.

## Belongs Here

- Health response builders.
- JSON response helpers with no-store defaults.
- Request auth parsing helpers such as bearer token readers.
- Cron secret checks.
- Future Hono middleware that is generic to backend services.

## Does Not Belong Here

- Dashboard proxy routes.
- Content import workflows or handlers.
- Gateway routing tables.
- Auth OAuth flow details.
- Phoenix GraphQL operations.
- Frontend hooks, components, stores, or styles.

Keep protocol constants and types in `@groupher/contracts`; keep runtime helpers
here.

## HTTP 工具

`@groupher/service/http` 提供 `requestBody`、`jsonResponse` 和 `jsonError`。
GraphQL 与 Import 的服务端代理共用 `requestBody`：GET、HEAD 返回 `undefined`，
其他方法读取原始 `ArrayBuffer`，不解析或重编码请求体。
Import 的响应复用 `jsonResponse`，默认保留 `Cache-Control: no-store`。
