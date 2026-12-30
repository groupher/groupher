# Import 文档索引

> 状态：current

单篇编辑器插入由 Import 处理，Office 文件走 Converter。批量 Docs 只写草稿，发布与导出各自授权。以下为当前工作树用法，部署与生产验收另行核实。

## 当前入口

1. 在 Workspace 打开 `/{community}/doc/import`，输入公开 GitHub 仓库、分支和文档根，或上传原生 v2 ZIP 并填写与清单一致的来源键。ZIP 代理用公开 `communityRef`，Worker 先向 Phoenix 校验登录人与导入权限，再登记归档。收到回执后调用 `startDocImport`。GitHub 直接发起 Job。[页面](../../frontend/workspace/src/routes/$community/doc/import.tsx) · [上传](m3-1/upload.md) · [代理回归](../../frontend/workspace/src/server/import.test.ts)
2. 用 URL 中的 `job` 恢复任务，按 `importJob` 返回的动作取消或重试。分析、审核、处理及失败时可取消，提交中不可取消。取消清理暂存正文，已提交单元保留。已完成、已取消或过期的任务再次取消只返回现状。相同命令和意图恢复原结果。调用 `retryDocImport` 必须传入 `importJob` 返回的当前失败代次 `retryGeneration: String!`。重试命令按账户、社区、Job、计划版本和服务端失败代次 `retryGeneration` 保存。同一代次丢响应时复用命令，新失败代次使用新命令。上传回执丢失时先核对登记状态，避免重复上传。未确认任务每人每社区最多五个，有效期一小时。[客户端](../../frontend/core/unit/DsbThread/CMS/Docs/Import/useLogic.ts) · [调度](m3-1/dispatch.md)
   执行超时后，先刷新原任务，等服务端返回重试动作。分析默认 15 分钟，每个应用单元默认 20 分钟，都受任务一小时有效期约束。到期立即停止接受旧尝试写入，页面可能在定时对账轮到该尝试前仍显示处理中。看到 `import_execution_timeout` 且允许重试时，使用原任务的重试操作。已成功的单元保留，过期任务须重新发起。权限失效时不能重试，目标或映射变化时须重新审核。[执行期限与手动重试](m3-1/dispatch.md#执行期限与手动重试)

3. 显式指定现有集合或新建规格。选择目标及正文关系后重算计划，再确认当前版本。来源集合、节点和正文分开识别，同名文件不能推断共享。审核页显示受影响位置、同级顺序调整、排除原因及跳过页面连带的 Pin。[审核页](../../frontend/core/unit/DsbThread/CMS/Docs/Import/PlanReview.tsx) · [计划](m3-1/plan.md) · [确认](m3-1/confirm.md)
4. Phoenix 冻结计划并登记尝试，Event Hub 派发，Worker 领取后转换并分批暂存。共享正文和硬依赖在同一单元提交，独立单元保留成功结果。检查编辑器草稿，按需先入队页面再选 Pin、Link，单独确认发布。[暂存](m3-1/staging.md) · [提交](m3-1/commit.md) · [写入回归](../../backend/api/test/groupher_server/cms/import/unit_writer_test.exs)
5. 在 `/{community}/doc/export` 选择集合和公开或草稿范围。核对依赖及损失后下载，草稿在准备与下载时都要复核权限。原生 v2 包保留页面结构和正文，Markdown 仅作有损导出。[导出合同](m3-1/export.md)

## 审核与来源管理

- 审核页列出选中页面、覆盖正文、同一单元的目标与依赖。已保存的跳过决定可以撤销，历史保留的本地版本可重新选择。改选后先重算，未解决的引用阻止确认。GitHub 重导仅对服务端标记的原映射逐项确认，默认不勾选。确认身份后仍需单独处理三方冲突，撤销确认后重新计算。[审核回归](../../frontend/core/unit/DsbThread/CMS/Docs/Import/JobTargets.test.tsx)
- 展开差异时，`docImportDifference` 按 Job、计划版本、目标、来源集合、节点和正文键读取单项。Phoenix 前后两次复核权限和映射，Worker 按服务端生成的 UTC 到期时间读取冻结正文。界面分列上次同步、来源和本地的正文、导航及附件，明确标记缺失、不可用、过期和截断。正文仅展示限量纯文本。关闭详情或换版后重新读取。[授权读取](../../backend/api/lib/groupher_server/cms/import/difference.ex) · [详情回归](../../frontend/core/unit/DsbThread/CMS/Docs/Import/Difference.test.tsx)
- 在导入首页打开「来源管理」。`docImportSources` 返回可见连接、集合映射、同步版本和可用动作。GitHub 检查更新和调整映射均通过 `checkDocImportSource` 创建新 Job。归档更新需重新授权上传。断开时确认保留草稿和公开内容，`disconnectDocImportSource` 校验连接版本与命令，在途任务阻止断开。查询失败时隐藏来源并清空当前账户和社区的缓存。[来源服务](../../backend/api/lib/groupher_server/cms/import/sources.ex) · [来源回归](../../frontend/core/unit/DsbThread/CMS/Docs/Import/SourceManager.test.tsx)

## 限制与拒绝

- 原生 v2 首次创建文章时取同一正文首个 Page 的导航标题作为文章标题。若原文章标题与导航标题不同，导出后在新社区导入无法无损还原独立文章标题。重导已有映射时保留目标文章标题，导航标题按导航决策更新。[正文写入](../../backend/api/lib/groupher_server/cms/doc_tree/workflows/import/materialize.ex)
- 原生 ZIP 压缩 50 MiB、展开 100 MiB、最多 5000 个文件、单文件 10 MiB。GitHub 归档压缩 50 MiB、展开 500 MiB，最多 5000 个文件、单文件 10 MiB，筛选后保留最多 100 MiB。暂存每批 1–4 条，请求最多 6 MiB，单份 BodyBag 最多 5 MiB。[GitHub 解包](../../backend/import/src/lib/import/platforms/github/repo/workspace/archiveExtractor.ts) · [原生校验](../../backend/import/src/lib/import/threads/docs/contracts/nativePackageInput.ts) · [批次回归](../../backend/api/test/groupher_server/cms/import/batch_staging_test.exs)
- 图片按[资源合同](m3-1/images.md)校验，仅支持独立 PNG 块，单图最多 10 MiB、800 万像素，限非交错 8 位灰度或 RGB，可带透明通道。缺失目标、锚点歧义、未授权资源和不支持的转换不得静默写入。页面级阻断仅在计划允许时跳过并重算，全局错误需修复来源后重新发起。警告可继续审核，排除项不会导入。诊断只展示安全路径、位置与固定文案。[诊断投影](../../backend/api/lib/groupher_server/cms/import/diagnostics.ex)
- 旧版本、权限变化或依赖漂移应重新读取任务并复核，禁止直接重放过期选择。未列出页按授权节点直达，隐藏目标拒绝公开跳转。可见性变化后重新核对导航和受众。

[本地验收与待办](roadmap/import-export-acceptance.md#本地进展) · [多集合合同](../feature/docs/roadmap/architecture/import-contract.md) · [交互设计](roadmap/import-export-ux.md)

## 升级范围

升级前须排空在途任务。历史已完成、失败和取消的任务仅保留记录及目标信息，迁移将其标记为已过期，计划版本设为 1。迁移不补造冻结计划或授权证明。即使原操作者仍有导入权限，现行 Job 查询也会因缺少冻结计划返回 `import_job_not_ready`。升级后新建的任务按现行流程分析、冻结计划和校验权限，读取不受历史记录影响。

[任务迁移](../../backend/api/priv/repo/migrations/20261229124000_scope_import_jobs_to_community.exs) · [计划表](../../backend/api/priv/repo/migrations/20261229125000_persist_import_plans_and_mappings.exs) · [Job 查询](../../backend/api/lib/groupher_server/cms/import/jobs.ex) · [计划授权](../../backend/api/lib/groupher_server/cms/import/plans.ex)

## 设计与历史资料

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

旧版 Preview、Process、Files SDK 与单目标示例用于追溯。当前运行说明以上述入口及分阶段合同为准。

[演进记录索引](roadmap/README.md)
