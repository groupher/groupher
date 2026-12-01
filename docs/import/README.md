# Import 文档索引

> 状态：current

单文件进入编辑器由 Import 处理来源，Office 文件转给 Converter。批量 Docs 经分析、Review、staging 后由 Phoenix 执行 apply。改动某一阶段时分别验证预览和实际写入。 [运行时边界](app-boundary.md) · [ApplyWorkflow](../../backend/import/cf-worker.ts) · [Apply 测试](../../backend/import/src/applyWorkflow.test.ts)

本目录集中维护批量/多来源导入的架构、产品流程、实施计划和联调记录。

| 文档                                                                         | 负责边界                                                       |
| ---------------------------------------------------------------------------- | -------------------------------------------------------------- |
| [`import-architecture.md`](./import-architecture.md)                         | 跨来源总体架构、公共术语、Worker/Phoenix 职责与持久映射        |
| [`markdown-title-normalization.md`](./markdown-title-normalization.md)       | MD/MDX 元数据标题、可见标题、导航标题与前导 H1 消费规则        |
| [`bulk-import.md`](./bulk-import.md)                                         | GitHub Docs Bulk Import 产品步骤、Review、冲突与验收           |
| [`roadmap/import-refactor-plan.md`](roadmap/import-refactor-plan.md)         | 历史重构计划与迁移证据                                         |
| [`import-file-sdk.md`](./import-file-sdk.md)                                 | PreviewStore、Files SDK、PostgreSQL staging 与临时对象生命周期 |
| [`import-process-log.md`](./import-process-log.md)                           | Preview/Job Process 投影、轮询与过程日志                       |
| [`import-plan.md`](./import-plan.md)                                         | 不可变 ImportPlan、Review 决策、Apply 确定性与演进路径         |
| [`article-publish-import-refactor.md`](./article-publish-import-refactor.md) | 共享 Import Content、Rich Editor codec、publisher 与 BodyBag   |
| [`import-error-handling.md`](./import-error-handling.md)                     | 联调错误复盘、Back/reset、重复来源覆盖与回归清单               |

阅读顺序建议：先看总体架构和产品流程；实施时再进入 Files SDK、Process 和 publisher；历史 refactor plan 仅供追溯，不作为当前实现入口；排查异常时从错误处理复盘进入对应边界。

[演进记录索引](roadmap/README.md)
