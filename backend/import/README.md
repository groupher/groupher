# Import

本地实现使用 Cloudflare Worker、Workflows 和 R2。Phoenix 管理 Job、权限、尝试和最终结果。Worker 取得授权后分析来源，保存不可变产物，提交摘要和完成凭据。当前切换状态以[调度合同](../../docs/import/m3-1/dispatch.md)及实际部署验收为准。

## 执行路径

- 单篇 Office 和文档 URL 由 Workspace 代理调用 [Hono 入口](src/app.ts)，分别校验服务身份和用户授权。Office 转换由 Converter 负责。
- 批量 Docs 由 Phoenix 的 Event Hub 消费者调用 POST /internal/import/dispatch。Worker 校验 service:phoenix、worker:import-api 和 import:dispatch。只接收尝试键，按[实例 ID](src/lib/import/core/workflowInstance.ts)查找或创建 Workflow。重复派发和创建响应丢失均按同一 ID 接续。
- [分析 Workflow](workers/importWorkflow.ts)先通过[回调客户端](src/lib/import/transport/phoenix/attempt.ts)领取任务。Phoenix 返回受信仓库、分支、文档根和有效期。Worker 固定实际提交，解包并保存来源。清单写入 import/previews/{instanceId}/dataset/manifest.json 后，按实际字节计算 SHA-256，使用 IMPORT_COMPLETION_SECRET 生成完成凭据。Phoenix 复核并生成权威 Plan。
- [原生归档上传](../../docs/import/m3-1/upload.md)先授权再保存 ZIP，分析时重新验证摘要和 v2 清单。原始文件仅供 Phoenix 复核，受支持的 PNG 进入后续授权，损坏或不支持的图片保留阻断。
- [单元 Workflow](workers/importApply.ts)领取后读取冻结版本，按单元选择正文，校验摘要及授权引用，调用[正文转换](src/lib/import/threads/docs/publisher.ts)生成 BodyBag，再暂存、提交或恢复。图片上传回执必须匹配冻结授权。
- [Preview](src/lib/import/preview.ts)按 Phoenix 已保存的 payload 核验 Job、版本和 Dataset 摘要，以 R2 条件写入保存原始字节。apply 先到时可按相同流程补齐。导出通过受信服务调用 /internal/import/export，按[导出协议](../../docs/import/m3-1/export.md)生成归档。
- 工作流通过[绑定配置](cloudflare.config.ts)访问 R2 和服务凭据。测试使用[本地夹具](test/fixtures/frameworks)与[调度及回调替身](src/applyWorkflow.test.ts)，不执行上游仓库代码。

## GitHub 导航解析接入

M3.2 的七类解析器使用[来源工作区](src/lib/import/threads/docs/contracts/sourceWorkspace.ts) TSourceWorkspace。files 中的 path 是仓库根相对路径，保留大小写，sizeBytes 是原始字节数。readText(path) 只读取清单中已有的文本，revision 为固定提交。受信 contentRoot 单独来自[领取响应](src/lib/import/transport/phoenix/attempt.ts)，根目录为 "."。

[GitHub Dataset](src/lib/import/threads/docs/githubDataset.ts)调用 parseGitHubNavigation(workspace, { root: source.contentRoot })，核对受信根，按导航顺序保存目录和正文。正文链接保留目标坐标和独立锚点，排除项及解析阻断写入诊断。当前 GitHub 来源以 github 为单一集合键，路径身份标记为 unresolved。七类来源的预期见[七仓清单](../../docs/import/m3-0/b/README.md)。

## 本地验证

```sh
pnpm --filter @groupher/import run dev
pnpm --filter @groupher/import run test -- src/app.test.ts src/applyWorkflow.test.ts src/lib/import/http.test.ts src/lib/import/core/workflowInstance.test.ts src/lib/import/core/preview-store/filesPreviewStore.test.ts src/lib/import/threads/docs/publisher.test.ts src/lib/import/archive.test.ts src/lib/import/threads/docs/contracts/nativePackage.test.ts src/lib/import/threads/docs/githubDataset.test.ts src/lib/import/threads/docs/rebuildReferences.test.ts src/importApply.test.ts
pnpm --filter @groupher/import run type-check
pnpm --filter @groupher/import run format:check
```

Document conversion is delegated to `backend/converter` on port 8000. Start
`pnpm dev:converter` and `pnpm dev:import` from the repository root. Dev Hub
uses the same commands through `make be.converter.start` and `make be.import.start`.
The local Portless hostname is `import.groupher.localhost`; the production
hostname is `import.groupher.com`.

服务凭据和 IMPORT_COMPLETION_SECRET 由运行环境提供。Managed
development uses `cf dev`, the Vite plugin, and the private Worker state directory.
Managed mode disables implicit project `.env` / `.dev.vars` loading; deployment
uses `cf deploy`. See
[central local configuration](../../docs/architecture/dev-hub-local-config.md).

框架夹具使用自包含的固定输入。新增配置形状时另建用例目录，测试期间不从远程仓库生成预期。

## 运行与部署

Worker `import` serves `https://import.groupher.com`. R2 stores previews
and source artifacts; `import-analysis` and `import-apply` run durable steps.
Phoenix remains the authority for user permissions, jobs and final writes.
The default `dev` command runs the same Worker entrypoint in workerd on port
8001, with locally simulated R2 and Workflows. The local service does not run a
standalone Node API server. Its name is `import`, matching production.

```sh
pnpm --filter @groupher/import run test:worker
pnpm --filter @groupher/import run type-check:workers
pnpm --filter @groupher/import run deploy
```

## 相关文档

- [`docs/import/app-boundary.md`](../../docs/import/app-boundary.md)
- [`docs/import/README.md`](../../docs/import/README.md)
- [`docs/import/import-architecture.md`](../../docs/import/import-architecture.md)
- [`docs/import/import-error-handling.md`](../../docs/import/import-error-handling.md)
