# Groupher Edge Router

`infra/edge-router` 是 Groupher 的生产边缘入口，运行在 Cloudflare Workers 上，负责把
公共域名请求路由到 Landing、Community、Auth、Phoenix 和 Press 等服务。它只负责入口路由、
请求头和基础协议处理，不拥有用户、社区或内容领域数据。

## 路由边界

```text
groupher.com/*, www.groupher.com/*
  -> Edge Router Worker
       -> Landing / Community / Auth Worker Service Binding
       -> Phoenix API / Press HTTPS origin
```

Dash、Apply、Assets Hub 和 Inspire Me 使用各自的 Worker 或服务入口；Edge Router 只在
明确的公开路径和绑定范围内转发，不复制各应用的业务路由。

## 第三方 GraphQL 限流

`POST https://groupher.com/api/graphql` 经 Edge 转发到 Phoenix。Worker 以 Bearer token 的 SHA-256 摘要调用 `API_TOKEN_RATE_LIMITER`，阈值在 [Cloudflare 配置](cloudflare.config.ts) 中调整，当前为每个节点每 60 秒 60 次。各节点独立近似计数。格式正确但已撤销的 token 也会经过限流；Edge 放行后由 Phoenix 验证有效性和权限。限流时 Worker 直接返回 429 和 `Retry-After: 60`，这是重试建议。产品浏览器入口 `/graphql` 使用独立的会话策略。

部署时在 Edge Worker 和 Phoenix 服务分别设置相同的高熵密钥 `API_TOKEN_ORIGIN_SECRET`。Worker 清理客户端提供的来源头，只向 token 路由的 Phoenix 上游注入 `x-groupher-api-origin`。生产 Phoenix 在验证用户凭据之前核对这个头，阻止通过公开源站绕开边缘限流。本地 Dev Gateway 和直连 Phoenix 的测试不经过 Cloudflare；Worker 的本地测试环境可单独验证 binding。

**生产 WAF 来源 IP 限流**于 2026-12-02 21:55（北京时间）启用，已回读 `http_ratelimit` 入口确认。规则按 `http.request.uri.path eq "/api/graphql"` 匹配，涵盖 `groupher.com` zone 内所有经代理主机的同名路径及所有 HTTP 方法。每个 Cloudflare 节点对同一来源 IP 每 10 秒超过 120 次的请求执行 `block`，持续 10 秒。即使请求更换 token，这层计数仍按 IP 累积；共享出口的集成共用该阈值。

发布时可在 Cloudflare WAF 核对规则集 `43116ddf42634c38887d9a8e39ca1a25` 中的规则 `4a89b825d544409a9f79538e9847ab2a`，并在 Security Events 中按规则 ID 检查命中情况。若误拦共享出口，需要单独回退这层 IP 限流，可在该 zone 的 WAF 限流规则列表中禁用这一条规则。Worker 按 token 的限流另由 `API_TOKEN_RATE_LIMITER` 控制。

**发布**时先在两端配置密钥并部署 Edge，再切换 Phoenix。排空仍会访问旧计数列的 Phoenix 实例后，执行删列迁移。通过正式域名验证统计查询、限流和换 token 后的转发；有效凭据直连生产源站应返回 403。边缘近似计数允许短暂超额。

**回退到 PostgreSQL 限流版本**时按以下顺序操作。

1. 已执行删列迁移时，先回退 `20261202020000_remove_api_token_quota`，确认 `account.api_tokens` 已恢复 `request_window` 和 `request_count`，供旧 Phoenix 使用。
2. 保持新版 Edge 注入来源头，并保留两端密钥，直到全部 Phoenix 实例完成回退。经正式域名用有效 token 查询一次统计，确认旧版正常提供服务。
3. 如需回退 Edge，此时再切换。只要还有新版 Phoenix 在接流量，提前移除来源头就会使该实例对有效请求返回 403。

## 本地开发与校验

```sh
pnpm --filter @groupher/edge-router run dev
pnpm --filter @groupher/edge-router run test
pnpm --filter @groupher/edge-router run type-check
pnpm --filter @groupher/edge-router run format:check
pnpm --filter @groupher/edge-router run deploy:dry-run
```

生产部署前应先确认下游 Worker 的 Service Bindings 可用，再部署 Edge Router；正式生产
部署使用手动 workflow，PR 和 `dev` 分支主要执行验证。部署后至少检查 `/health`、首页、
Community 页面和 Auth provider 入口。

## 相关文档

- [`docs/deploy/README.md`](../../docs/deploy/README.md)
- [`docs/gateway/README.md`](../../docs/gateway/README.md)
- [`docs/infra/contracts/health.md`](../../docs/infra/contracts/health.md)

## MCP 专用入口

构建 Edge Router 时通过部署环境注入与 MCP Worker 相同的 `MCP_RESOURCE`。用 `MCP_ACCESS=restricted` 和 `MCP_ALLOWED_IPS` 限定浏览器及客户端的验收出口，验收通过后切换为 `public`。其 HTTPS 主机上的 discovery、同意、回跳、`POST /oauth/token` 和 MCP 协议根路径 `/` 转发至 `MCP` Service Binding。Provider 将换码与撤销公布在同一个 `/oauth/token` 端点。MCP 主机拒绝其它路径，Phoenix 控制入口、本地预注册及测试 fixture 都留在各自宿主。

Edge 保持请求方法、请求体、协议头和手动重定向，只在同意及回跳路径转发 Cookie。响应保留认证挑战、重试时间及多条 Set-Cookie，并设置 `Cache-Control: no-store`。Edge 生成请求 ID，MCP Worker 将它传到 Auth 和 Phoenix 供日志关联。API token 限流和源站证明继续只用于 `/api/graphql`。

配置细节和发布顺序见 [MCP Worker](../../backend/mcp/README.md#生产配置准备)。在本地运行 `pnpm --filter @groupher/edge-router test` 验证路由、头部、请求体和失败行为。
