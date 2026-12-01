# Press

> 状态：current

Press 从 origin DTO 渲染公开 Markdown、RSS、Atom 和 JSON Feed。更改发布后刷新时，同时核对公开读取的 ETag、缓存和有社区范围的内部失效请求。[公开与失效处理](../../backend/press/src/app.ts) · [输出与失效测试](../../backend/press/src/app.test.ts) · [投递合同](effect-delivery.md)

- [Phoenix 公开正文 R3 改接](../migrations/article-public-body-r3.md)：工作区的详情、feed、manifest 已使用 PublicBody；目标环境及真实外部投递尚未验收。
- [部署记录](./cloudflare-workers-deployment.md)：生产已硬切 Cloudflare Workers，旧 Fly app 已删除；验收证据与未完成项。
- [独立任务与 Search 语义](./effect-delivery.md)：ASCII 说明、发布/可见性范围、旧队列不兼容边界与 fixture 隔离。
- [运维工具](../../ops/press/README.md)：发布、隔离 preview、Free 告警和 route 复核。

保持 Workers Free，超限拒绝、不升级、不回退。

[演进记录索引](roadmap/README.md)
