# @groupher/contracts

Shared protocol contracts for Groupher runtimes.

This package is intentionally framework-free. It may be imported by frontend apps,
Node backend services, local tools, and tests without pulling in React, Hono,
Next.js, filesystem code, or product business logic.

## 维护与验证

从仓库根目录执行 `pnpm contracts:report --json` 查看清单，`pnpm contracts:generate --only notice` 生成单项，`pnpm contracts:check` 只读核对全部合同。公开 GraphQL 签名报告保留 `pnpm contracts:report` 入口。详见[合同维护指南](../../docs/architecture/contracts-maintenance.md)。

## Belongs Here

- Cookie names shared across Auth, Gateway, and browser clients.
- Service-to-service header names.
- Health response schema names and TypeScript types.
- Stable protocol-level error and endpoint names when they become shared.
- Gate action names shared by frontend UI admission and Phoenix authorization.

## Does Not Belong Here

- Hono handlers or middleware.
- Fetch clients with runtime behavior.
- GraphQL queries or mutations.
- Dashboard, import, or Phoenix business logic.
- Frontend hooks, components, styles, or stores.

If a contract needs runtime dependencies or side effects, put the protocol type
here and the runtime helper in `@groupher/service`.

## 登录提示 Cookie

`@groupher/contracts/auth` 的 `hasSignedInHintCookie` 对传入的 Cookie header
精确匹配 `groupher-auth.signed-in=1`，供 Community 和 Dash 共用。
宿主负责读取请求 header；该函数没有框架依赖或副作用。
登录提示不代表有效会话，不能替代认证和授权。
