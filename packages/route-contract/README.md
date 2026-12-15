# Groupher Public Route Contract

This workspace owns the runtime-neutral hostname and path classification shared
by the production Cloudflare `edge-router` and the local Node gateway.

It contains no fetch implementation or framework/runtime dependency. Product
routes belong here; HMR, development assets, Portless, and WebSocket routing
remain in the gateway adapter.

MCP 路由由 `resolvePublicRoute` 的 `mcpHost` 启用。该主机只接收固定 OAuth discovery、同意、回跳、令牌与 Streamable HTTP 路径及对应方法。源站授权控制和本地注册不公开。路由及代理头行为见 [Edge Router](../../infra/edge-router/README.md#mcp-专用入口)。
