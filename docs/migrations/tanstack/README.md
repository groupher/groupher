# TanStack App Rewrite

> 状态：current

本目录集中记录 Community、Landing、Inspire Me 等应用迁移到 TanStack
Router/Start 期间的基线、方案、评审和后续优化。

## 当前升级

- [`start-stable-upgrade.md`](./start-stable-upgrade.md)：TanStack Start 1.0 Stable
  升级范围、兼容点、验证与回滚计划。

## Dash

- [`dash/v1.md`](./dash/v1.md)：首次 Dashboard spike，已完成。
- [`dash/v2.md`](./dash/v2.md)：Dashboard 与 Dash 并行时期的历史架构共识。
- [`dash/v2-review.md`](./dash/v2-review.md)：V2 评审记录。
- [`dash/v3.md`](./dash/v3.md)：Dash 迁移实施记录。当前宿主用法见 [Dash](../../workspace/README.md)。

## Community

- [`community-v1.md`](./community-v1.md)：Community TanStack V1 应用边界。
- [`community-v2.md`](./community-v2.md)：Community V2 首屏依赖与查询边界。
- [`community-baseline.md`](./community-baseline.md)：Community 构建基线。
- [`detail-preview.md`](./detail-preview.md)：详情与 Preview 路由。
- [`route-improve.md`](./route-improve.md)：Community Route 评审。

## Landing 与其他应用

- [`landing-rewrite.md`](./landing-rewrite.md)、[`landing-rewrite-v2.md`](./landing-rewrite-v2.md)、
  [`landing-rewrite-v3.md`](./landing-rewrite-v3.md)：Landing Rewrite 版本记录。
- [`inspire-me-v1.md`](./inspire-me-v1.md)：Inspire Me V1。
- [`layout-split.md`](./layout-split.md)：应用 Layout 拆分。

## 共享查询与性能

- [`optimistic-operation.md`](./optimistic-operation.md) 与
  [`optimistic-read-your-writes.md`](./optimistic-read-your-writes.md)：乐观操作与一致性。
- [`query-sync-cache.md`](./query-sync-cache.md) 与
  [`query-cache-scope-review-followup.md`](./query-cache-scope-review-followup.md)：Query Cache。
- [`tanstack-vs-nextjs.md`](./tanstack-vs-nextjs.md)：框架与产物对比。
