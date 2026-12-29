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

Workspace、Apply、Assets Hub 和 Inspire Me 使用各自的 Worker 或服务入口；Edge Router 只在
明确的公开路径和绑定范围内转发，不复制各应用的业务路由。

## 第三方 GraphQL 限流

社区集成请求 `POST https://api.groupher.com/graphql`。API Worker 先用 Cloudflare 提供的客户端 IP 检查每 10 秒 120 次的额度，再验证 Token 形式并用 SHA-256 摘要检查每 60 秒 60 次的额度。绑定在各 Cloudflare 节点独立近似计数。名称和阈值见 [API Worker 配置](api-worker/cloudflare.config.ts)。

Worker 清理外部提供的 `x-groupher-api-origin`。通过两层限流的社区 Token 请求带来源证明回源 `groupher-api.fly.dev`，由 Phoenix 验证凭据和权限。Worker 和 Phoenix 保有相同的 `API_TOKEN_ORIGIN_SECRET`。根域 Edge Router 使用同一密钥为 Widget 保持可信客户端 IP。无来源证明的直连社区请求返回 403。

社区 Token 使用非 POST 方法时返回 405 和 `Allow: POST`。超额时返回 429 和相应的 `Retry-After`。缺少可信客户端 IP、限流 binding 故障或来源密钥缺失时返回 503，并写入运维事件。其他凭据与匿名流量绕过社区限流。产品同源 `/graphql` 拒绝社区 Token 后按会话或匿名身份处理。

`pnpm --filter @groupher/edge-router run test:worker` 用隔离 workerd 验证绑定和共享出口，`pnpm --filter @groupher/edge-router run deploy:api:dry-run` 验证域名和部署配置。[生产切换](../../docs/deploy/runbooks/graphql-api-domain.md)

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
