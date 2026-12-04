---
name: import
description: 排查或修改 Groupher 内容导入流程，包括将单个来源导入编辑器，以及审核和应用 Docs 数据集。涉及格式转换、暂存、来源映射和导入恢复时使用。
---

# 内容导入

先查阅[运行时职责边界](../../../docs/import/app-boundary.md)。Import Worker 读取外部来源，协调分析和应用流程。Converter Worker 转换受支持的办公文档。Cloudflare Workflows 执行工作流，R2 保存临时产物。Phoenix 负责准入、持久化任务、BodyBag 暂存和领域事务。从 `backend/import` 和 `backend/converter` 追踪实际部署的入口。[运行时指南](../../../docs/import/runtime-migration.md)

## 单条导入

明确来源格式、目标 thread 和预期结果。插入编辑器时，在编辑器里验证导入的内容。需要持久保存时，沿目标通常使用的[内容发布](../content-publisher/SKILL.md)和 Phoenix 写入路径保存，再重新加载文章。保留各 thread 的权限、版本检查和必填字段。Markdown/MDX 可以直接进入共享编解码器；只有受支持的文件格式才走转换器。[编解码与发布契约](../../../docs/import/article-publish-import-refactor.md)

## 批量导入 Docs

选定一个来源修订版本，沿分析、SourceTree、Review、选中的计划、暂存、Docs 原子应用和来源映射逐步追踪。检查应用中断后能否重试、能否发现目标修订版本已变化，以及事务失败后 Docs 树能否保持一致。测试框架适配器时，核对标题来源、审核决定和层级关系是否保留。成功预览只能验证应用之前的阶段。[批量导入流程](../../../docs/import/bulk-import.md) · [ImportPlan](../../../docs/import/import-plan.md) · [错误恢复](../../../docs/import/import-error-handling.md)

针对改动阶段运行相应的 Worker 检查；修改暂存、授权或应用逻辑时，同时运行 Phoenix 集成检查。编辑器或 Review 交互变更时，用浏览器验收。[导入文档索引](../../../docs/import/README.md)
