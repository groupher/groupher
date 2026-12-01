# Analysis

> 状态：in-progress

Article Insights 从业务指标事件聚合文章趋势，Dashboard 的 Web Trends 从 Umami 读取站点访问统计。修改统计口径时先确定指标来源。 [Article 指标](../../../backend/api/lib/groupher_server/analysis/article_insights.ex) · [查询入口](../../../backend/api/lib/groupher_server_web/resolvers/cms/analysis.ex) · [指标测试](../../../backend/api/test/groupher_server/analysis/article_insights_test.exs)

Article Insights 已实现；Umami Web Analysis 仍有部署与后续阶段未完成。

- [`article-insights.md`](article-insights.md)：Groupher 自有 Article 业务指标趋势；V1 已落地，生产调度、权限和边界仍需部署验收。
- [Dashboard Web Trends](../../umami/README.md)：已部分实现的 Umami provider 适配与 Dashboard Web Trends。
