# M3.3 批量暂存交接

接续 [调度合同](dispatch.md) 和 [计划合同](plan.md)。以下为实现约定，模型及路由由对应维护者接入。暂存只处理已冻结单元中的正文，不能创建目标、修改草稿或发布。

## 服务入口

Worker 使用 audience `phoenix:import-api`、scope `import:write`。POST `/internal/import/stage` 和 `/internal/import/resume`，对应 `CMS.Import.Staging.stage(principal, input)` 与 `CMS.Import.Staging.resume(principal, input)`。外部 JSON 用 camelCase，CMS 参数顶层用 atom snake_case，items 内部也用 atom snake_case，BodyBag 保留 Publisher 的 JSON 字符串键。服务端从认证主体、Job 及冻结计划恢复用户、社区和目标，拒绝客户端补充身份或权限。

两个入口都接收 `{jobId,phase:"apply",planRevision,unitId,attempt,instanceId,planDigest,datasetDigest}`。UUID 为规范小写，版本与尝试为正整数。实例 ID 严格等于 `import-{jobId}-apply-{attempt}-{planRevision}-{unitId}`。摘要是 64 位小写 SHA-256。每次请求检查当前计划和 Dataset、有效期、尝试、领取主体、来源连接及 Gate。旧尝试、取消、过期、未领取或换版不得写入。鉴权后由 Jobs.lock_unit/2 在事务内按 Job、Attempt、目标顺序加锁，Item 依内容键排序。已提交单元通过 apply 恢复回执，暂存和续传返回 import_job_not_ready。

stage 额外接收 `items`。每批 1–4 条，包含 `contentKey`、`sourceDigest` 及且仅有一种结果。

- `bodyBag` 使用 Publisher 的完整九字段形状。Phoenix 使用 BodyBag.cast 校验正文和实际字节。Publisher 的 bodyHash 基于去掉临时 ID 的规范正文，完整结果另算稳定摘要。相同正文的派生字段改变也视为异文。
- `skipped: {code:"content_too_large"}` 明确记录容量超限。
- `failed: {code,message,stage}`，stage 为 source、conversion 或 validation。code 最多 120 字符，message 最多 2,000 字符。禁止携带正文、凭据和受限路径。

Web 在解析前限制原始请求体 6 MiB，向 CMS 传入实测 `request_bytes`，不接受 Worker 自报。CMS 另核对紧凑 JSON 字节和每个 BodyBag 的 5 MiB 上限，均含边界。单篇超过容量需明确诊断，批次超限拆批。缺字段、额外字段、重复键、无效结果及超限拒绝整批，返回 `import_input_invalid`。源摘要、计划摘要或已落库结果不同返回 `import_intent_conflict`，其余错误沿用调度合同。

成功返回 `{:ok, %{job_id, plan_revision, unit_id, attempt, counts, staged, replayed}}`。counts 是当前单元 `%{total, pending, ready, skipped, failed}`，staged 和 replayed 是本批按输入顺序分类的内容键数组。resume 接收相同身份字段，返回 `{:ok, %{job_id, plan_revision, unit_id, attempt, counts, pending_keys}}`。仅显式续传请求读取本单元待处理键，按键排序。Worker 只发送缺失项，完成后调用单元应用入口，禁止据暂存结果自动发布。

## C 组模型交接

按 C 组模型接入。计划摘要读取 `import_plans.digest`，按 Job 与当前 planRevision 定位。Job 已有 `dataset_digest`、`plan_revision`。Job.Item 的逻辑唯一键为 `(job_id, plan_revision, unit_id, content_key)`，冻结 `source_digest`，持久化 `result_digest` 及现有 content_status、body_hash、skip_code、error_code、error_message、error_stage。正文按 `job_item_id` 唯一关联 Job.Body，保留 job_id、body_bag、body_hash、body_size_bytes。正文不再以 external_ref 标识。Job.Attempt 已含单元及版本身份，尝试号只控制写资格。

冻结计划时每单元按 contentKey 为 contentDecision 为 create 或 update 的正文建一份待暂存 Item。已明确共享的正文只建一条，独立副本使用计划确定的内容身份。来源连接与 sourceKey 随 Job 固定。Job.progress 的字符串键 `"units"` 以 unitId 为键，值为含五个计数的 map。初始 total 与 pending 等于待暂存条数，其余为 0。Job.progress 的 `"bodies"` 保存全任务相同计数。重试沿用当前版本的已核验结果，重新计划由计划所有者初始化新版本计数，保留已提交单元。

单批预取仅本批条目，按结果分类批量写入。首次从 pending 迁移到对应结果时两级计数等量增减，同摘要重送不写入、不增加计数。结果摘要对完整结果做确定性编码，包含结果类型及内容。仅单元 pending 首次归零时核对该单元的实际分组计数。只在 processing 且尝试已领取时允许新写入。部分失败保留诊断，单元应用仍需核对完整计划，不能跳过失败正文。正常批次不扫描未提交条目，明细由独立入口分页读取。

## 提交与 Web 对接

G 组当前 controller/import.ex 已按本合同调用 stage/2、resume/2，middleware/import_stage_body.ex 负责原始请求大小及重复属性。counts 内部使用 JSON 字符串键，响应顶层由 Web 映射 camelCase。Worker 不传 requestBytes。

单元提交沿用 [commit.md](commit.md) 的 Staging.lock_ready(job, attempt)。在调用方事务内重读冻结 Plan 和 Dataset，按目标键推导待写正文，核对完整 Item 和 Body 集合、原始 sourceDigest、BodyBag 字节和完整结果摘要。缺少正文、失败、跳过、异文均拒绝。只改导航的单元初始化计数全为零，返回空 map。调用方提交成功后消费暂存。新尝试复用已核验的 ready 条目，失败或跳过需重审处理，禁止静默应用。
