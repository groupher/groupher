# Gate 演进

> 状态：current

当前用法与示例见 [Gate](../README.md)，读写上下文见 [Context](../context.md)。

| 阶段            | 设计与记录                                                                                                 |
| --------------- | ---------------------------------------------------------------------------------------------------------- |
| historical · V2 | [读写准入](read-write-admission.md)、[切换记录](implementation-history.md)、[早期入口](legacy-overview.md) |
| historical · V3 | [Article 与 Doc 边界设计](article-doc-boundaries.md)                                                       |
| historical · V4 | [typed Context 的引入](typed-context.md)                                                                   |
| historical · V5 | [Scope.Query 分发与命名](scope-query.md)                                                                   |
| planned         | [Lifecycle 清理设计及被后续方案替代的部分](lifecycle-cleanup.md)                                           |

跨模块实施范围和验收分别见[读取与操作准入收口](../../../migrations/gate-admission-convergence.md)、[Article 编辑准入](../../../migrations/article-working-copy-gate-policy-fix.md)和 [Doc 公共读取实施记录](../../../migrations/docs-public-read-scope-implementation.md)。
