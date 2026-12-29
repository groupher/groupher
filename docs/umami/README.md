# Umami 文档索引

> 状态：current

Dash Trends 的服务端加载经 GraphQL 进入 Analysis.Web，再由 Umami adapter 读取访问统计。修改产品 DTO 时核对 Dash 取数、社区权限和 provider 映射。部署记录与产品功能验收分别查阅。 [Dash 加载](../../frontend/workspace/src/server/trend.ts) · [Web adapter](../../backend/api/lib/groupher_server/analysis/web/provider/umami.ex) · [分析查询测试](../../backend/api/test/groupher_server_web/query/analysis_test.exs)

- [`fly-migration.md`](./fly-migration.md)：已完成的 Fly.io 迁移、运行边界和部署概况。
- [`integration.md`](./integration.md)：第三方分析集成方案。
- [`realtime.md`](./realtime.md)：实时分析设计。

[演进记录索引](roadmap/README.md)
