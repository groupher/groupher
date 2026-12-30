# M3.3 确认与执行

沿用 [计划](plan.md)、[暂存](staging.md) 和 [提交](commit.md) 合同。

## G 与 F

登录用户调用 confirmDocImport，必传 community、jobId、planRevision、commandId、decisions。community 为社区 slug，jobId 和 commandId 为 UUID，planRevision 为正整数。decisions 直接取当前 importJob.plan.decisions，正文项为 `{targetKey,contentKey,action}`，导航项为 `{targetKey,sourceCollectionKey,nodeKey,action}`，仅接受 `keepLocal` 或 `useSource`。单项定位互斥，无决定传空数组。仅允许当前 reviewing 计划且 conflicts 为空。共享正文更新须有明确 useSource 决定。确认界面展示实际目标、决定和共享影响，禁止提交客户端树、正文或权限。请求重试沿用原 commandId，修改计划或决定后使用新 ID。

G 调用 CMS.confirm_doc_import(community,job_id,actor,%{plan_revision: revision,command_id: uuid,decisions: decisions})，返回同 importJob 的 Job 投影。正文项传 `target_key`、`content_key` 和 `action`，导航项传 `target_key`、`source_collection_key`、`node_key` 和 `action`。同命令同意图返回当前进度，异文或旧版本返回 import_intent_conflict。预览冲突或状态不允许返回 import_job_not_ready。执行失败沿用 retryDocImport，新命令只重试失败单元。

## C 与 E

CMS 委托 CMS.Import.Confirmation.confirm/4。Jobs 在已锁定 Job 的事务内调用 CMS.Import.Execution.retry(job, community, actor, command_id)，返回 {:ok, job} 或 {:error, reason}。确认重读冻结计划、权限、目标版本、映射和受众，按单元登记尝试、暂存预期与 Dispatch.publish，同事务保存命令及更新 Job。成功单元保留，每个失败单元独立递增 attempt，同一尝试共享一个实例。Worker 领取和提交沿用服务鉴权及完整身份核验。

apply 领取使用 POST /internal/import/claim，携带 jobId、phase、attempt、planRevision、unitId、instanceId。返回 {claimed:true,expiresAt,planDigest,datasetDigest,datasetRef,references}。references 按 contentKey 索引，内部键为 links、assets。链接只使用已授权的目标站内路径，图片只使用当前任务已暂存或绑定的 public_ref。同一主体和实例可恢复，过期或已被替换的尝试拒绝。失败 POST /internal/import/fail 附加 errorCode、retryable，返回 Job 投影。其他单元继续执行，全部终态后汇总失败或完成。

## 预览保存

Plans.save 在冻结事务内调用 Execution.preview(job, revision)。独立事件 doc_import_preview_requested 的身份为 job_id、plan_revision，沿用原调度监听器。监听器在事务外向 /internal/import/preview 发送 {jobId,planRevision}，沿用 import:dispatch 服务凭据。Worker 通过服务端 plan 入口读取 payload 原始字符串，校验 planDigest 后按任务及版本保存，返回 {jobId,planRevision,planDigest}。用户入口只读公开计划投影。投递重试沿用原版本，旧计划拒绝。
