# ViewTracker 演进记录

> 状态：current

当前用法见[模块入口](../README.md)。

- [Article View Cloudflare 防滥用待办](edge-protection.md)：独立的 Edge rate limit、Bot/crawler evidence、origin 收口与生产观测 backlog。
- [ViewTracker V1：有效阅读追踪](read-tracking.md)：历史设计；其仍有效的身份与准入规则已由当前语义文档和 RequestActor 合同承接。
- [Article View 计数简化方案](synchronous-counts.md)：已实施的 direct-cutover 设计记录；删除 View transport receipt 与客户端幂等 ID，统一 RequestActor 和前端 Article 状态组装。
- [ViewTracker V2：独立当前浏览汇总](view-summary.md)：已删除异步实现的历史合同，仅用于解释旧 `ViewEvent/ViewSummary/Oban` 设计，不是当前实现。
