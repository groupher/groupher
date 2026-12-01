# Gateway

> 状态：current

本地请求经 Dev Gateway 到达应用；生产域名路由由 Edge Router 处理。修改路径转发时分别核对这两个入口。 [本地路由测试](../../infra/dev-gateway/src/app.test.ts) · [生产路由入口](../../infra/edge-router/src/index.ts) · [路由测试](../../infra/edge-router/src/index.test.ts)

- [`roadmap/hono-migration.md`](roadmap/hono-migration.md)：Gateway Hono 迁移设计与实施记录。
