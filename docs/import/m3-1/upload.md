# M3.2 归档上传与验证交接

本文件约定 F、A、G、C 的调用边界。来源和清单见[计划合同](plan.md)。Worker 只处理授权上传及分析，Job 由登录 GraphQL 创建。

## Workspace → Worker

- F 通过 Workspace 登录代理 POST /api/docs/import/archives?communityRef=cm_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa&sourceKey=product-manual。communityRef 为 cm_ 加 32 位小写十六进制公开引用，sourceKey 为用户选定的显式来源键，按 URL 编码。请求体是原始 ZIP 字节，Content-Type 为 application/zip。禁止 JSON、base64、客户端指定 communityId、actorId、artifactRef、digest 或 proof。禁止把源文件放入 URL 或日志。
- Workspace 沿用 proxyImportRequest 的服务身份 service:workspace、受众 import:internal-api、权限 docs:import:proxy。仅服务端附加 X-Groupher-User-Authorization，移除浏览器传入的凭据及身份头。Worker 同时验证服务和用户会话。上传最多 50 MiB，空包、声明超限或读取超限拒绝。请求和响应均禁止缓存。
- 成功 HTTP 200 返回 {source:{platform:"archive",sourceKey,artifactRef},expiresAt}。F 将 source 原样提交 startDocImport，另传 community 和 commandId。失败返回 {errorCode,retryable}。输入错误 400，凭据错误 401，撤权 403，超限 413，服务不可用 503。无权响应不含文件、正文或引用。

## Worker → Phoenix

- G 提供 POST /internal/import/archive/authorize。服务身份 service:import、受众 phoenix:import-api、权限 import:write，另带原用户 X-Groupher-User-Authorization。请求 {communityRef,sourceKey}。Phoenix 解析公开引用并验证真实登录人和社区导入权限，返回 {communityId,actorId,sourceKey}。actorId 为服务端解析的正整数。现有 sessionState.delegationSubject 为不可逆摘要，不能据此推算 actorId。
- A 先授权再读取上传字节。验证 v2 格式及声明的 sourceKey，按随机 UUID 将原始 ZIP 不可变保存到 import/uploads/{uuid}.zip。随后调用计划合同中的 POST /internal/import/archive，使用授权返回的 actorId 和 communityId、原始字节 SHA-256、UTC 到期时间和 HMAC 凭据。有效期 1 小时。G 返回 {artifactRef,sourceKey,expiresAt}。登记时 C 重新核对授权，只有成功登记的引用可被同一用户、社区和来源领取。未确认登记的对象按到期回收，响应不确定时禁止提前删除。
- 领取返回 {platform:"archive",sourceKey,artifactRef,digest}。A 只读该引用，复核原始字节摘要并使用 v2 ZIP 解码。解包原始文件按路径核对，保留图片阻断诊断，正文和资源只落 R2。事件和 Workflow 入参只含尝试键。

## 原始文件按引用验证

按[计划合同](plan.md)由 Phoenix 在事务外逐文件读取。Worker 解包后将已验证原始字节保存到 import/previews/{instanceId}/dataset/package/ 下，先写正文与资源，再写 manifest.json。完成请求只传 Dataset 清单和凭据。

- Phoenix POST /internal/import/package-file，服务身份 service:phoenix、受众 worker:import-api、权限 import:dispatch。JSON 为 {jobId,phase:"analyze",attempt,instanceId,path}，只允许该实例的 manifest.json 及清单引用的正文和资源。响应为 application/octet-stream，无缓存。每个文件最多 10 MiB，合计 100 MiB，最多 5000 个文件。禁止任意对象键、跨实例路径、路径穿越及未列入清单的文件。
- C 先读 manifest.json，核对 nativeManifestDigest，再按清单逐个读取原始文件，独立运行 NativePackage.validate/1。核对实例、来源、文件集、正文与资源摘要及阻断项后冻结清单。完成响应丢失时复用同一清单和凭据。原始文件不进入 Job、Outbox、Plan 或用户投影。

## 对账与预览

- E 通过 POST /internal/import/status 提交与派发一致的尝试键和服务身份。成功返回 {instanceId,status}，仅查询实例。重复派发命中 errored 或 terminated 时返回 HTTP 409 {instanceId,status,errorCode:"import_workflow_failed",retryable:false}。查询不可用返回 503。
- Phoenix 在计划冻结后 POST /internal/import/preview，使用与派发一致的服务身份，提交 {jobId,planRevision}。A 通过 POST /internal/import/plan 取回已冻结 Plan。G 提供 payload 字符串（原始完整 JSON）、planDigest 和 datasetRef。A 校验原字节摘要、Job 与版本后不可变保存，返回 {jobId,planRevision,planDigest}。用户只通过 Phoenix 读取授权投影。

## Apply Workflow 接入

B 独占 backend/import/workers/importApply.ts，导出 runImportApply(event, step, artifacts) 返回 Promise<void>。event 类型为 WorkflowEvent<Dispatch>，step 为 cloudflare:workers 的 WorkflowStep，artifacts 为 R2Bucket。A 在 cf-worker.ts 转交完整事件，B 负责领取、续传、暂存、提交及执行失败回调。

预览服务通过 src/lib/import/preview.ts 的 readFrozenPlan(jobId, planRevision, store) 验证并持久化计划与 Dataset。B 按同一合同核验计划，并从分析实例读取正文。使用 store.getBody(instanceId, content.bodyRef) 取回 Plate 节点数组，缺件为 null。暂存、恢复与提交使用原 attempt.instanceId，追加两个摘要。postImport 使用既有 service:import 身份，错误为 CallbackError。publishSource(contentKey, body) 生成单项结果，externalRef 对应 contentKey。正式回调字段见 staging.md 与 commit.md。

## 图片与内部链接接入条件

A 提供 src/lib/import/threads/docs/rebuildReferences.ts 的 rebuildReferences(body, references)。B 在读取原始 Plate 后、publishSource 前调用。references 由 Phoenix 逐单元授权返回，包含来源正文的 sourceCollectionKey、links 数组和 assets 对象。links 每项为 {contentKey,sourceCollectionKey,nodeKey,href}，href 是已授权目标的站内路径，格式为 /{community}/doc?collection={collectionSlug}&node={treeNodeId}，使用授权映射中的编码值并保留来源锚点。assets 是按当前正文 assetKey 索引的 assetPublicRef。只有内容键时优先匹配引用者所属来源集合的唯一有效位置，缺少本地位置时仅接受全局唯一且已授权的位置；集合与节点成对时校验对应内容键；缺件、歧义、跨目标绑定矛盾一律中止。图片保持原位，用 assetPublicRef 替换 assetKey，保留节点 ID。B 不生成 URL、资源 ID 或映射。分析只校验原始归档和图片字节，单元领取后才申请图片授权。

领取返回已授权的冻结节点映射，目标节点使用现有 treeNodeId 或预分配 plannedNodeId。A 只接受唯一的冻结目标和合法编码地址。B 上传原图并核对稳定回执后重建正文，M 在提交事务内绑定到文章，L 核对冻结目标及资源授权。没有有效映射或回执时中止，不能猜测地址或资源 ID。仅支持非交错、8 位灰度或 RGB PNG，可带透明通道，最多 800 万像素和 10 MiB。预检失败保留 unsupported_image 阻断，上传前再次校验。Assets Hub 写入前独立验证。首次领取允许 assets 为空，重试时已暂存引用须与回执一致。

apply 先于 Preview 事件到达时，readFrozenPlan 直接验证 Phoenix 返回的原始 payload、Plan 摘要、Job、版本、分析实例及 Dataset 摘要。用 R2 条件创建保存原始字节，已有对象只允许完全相同的内容。后到的 Preview 事件按同一流程幂等确认。任何调用都不重新生成 Plan。

### 原图上传

B 在生成 BodyBag 前从冻结 Dataset 的 assets 读取原图，复核摘要后调用 src/lib/import/transport/phoenix/attempt.ts 的 uploadAsset(identity, bytes, digest)。identity 是八个执行键加 targetKey、contentKey、assetKey。Worker 向 Phoenix POST /internal/import/assets，Content-Type 为 application/octet-stream，x-import-asset 是紧凑 JSON，非 ASCII 字符用 JSON 转义。请求体仅原图，最多 10 MiB。G 需返回 {assetKey,digest,sizeBytes,assetPublicRef}。A 校验摘要、大小和引用，返回稳定 assetPublicRef，B 按正文建立映射后调用 rebuildReferences。M 在身份与摘要复核后绑定并复用该引用。B 只提交本单元选择的正文，禁止对未选目标暂存。多目标共享同一 Article 时，必须先明确唯一正文写入目标和一致的授权引用。
