# M3.1 Job 与调度合同

## 用户操作

Workspace 使用登录会话。GraphQL 使用 community 现有社区定位参数，服务端从会话取 actor。业务入口在 GroupherServer.CMS，返回 `{:ok, projection} | {:error, reason}`。Web 转换 camelCase 与 snake_case，内部状态用 atom，外部用小写字符串。

| GraphQL                | CMS                                                                | 输入                                       |
| ---------------------- | ------------------------------------------------------------------ | ------------------------------------------ |
| startDocImport         | start_doc_import(community, actor, input)                          | commandId、source                          |
| importJob              | doc_import_job(community, job_id, actor)                           | jobId                                      |
| cancelDocImport        | cancel_doc_import(community, job_id, actor)                        | jobId                                      |
| retryDocImport         | retry_doc_import(community, job_id, actor, command_id, generation) | jobId、commandId、retryGeneration: String! |
| selectDocImportTargets | select_doc_import_targets(community, job_id, actor, targets)       | jobId、targets                             |

commandId 是 UUID 字符串。source 为 `{platform:"github", repo:"owner/name", branch:"main", contentRoot:"docs"}`，根目录用 "."。repo 小写规范化，分支和根路径保留大小写。归档来源 `{platform:"archive", sourceKey:"显式来源键", artifactRef:"已授权上传引用"}` 待 M3.2 接入授权上传，M3.1 返回 import_input_invalid。来源由 Phoenix 绑定社区连接，包内声明不能证明归属。相同操作者、社区、来源、命令和意图恢复原 Job，异意图冲突。分析前不要求集合。未确认 Job 每人每社区最多 5 个，有效期 1 小时，UTC。重试只允许可重试失败，原命令重放不产生第二次尝试。

projection 返回 `{jobId, status, planRevision, expiresAt, progress, targets, errorCode, retryable, retryGeneration, actions}`。jobId 是 UUID，planRevision 为整数，初始 0，expiresAt 为 UTC ISO 8601。status 为 analyzing、reviewing、processing、applying、completed、failed、cancelled、expired。actions 为 cancel、retry、selectTargets 的可用子集。progress 为对象，targets 为数组，errorCode 可空。拒绝跨社区和其他操作者读取。客户端不传 attempt。Job 投影中的 `retryGeneration` 可为空。重试时必须提交当前失败代次的非空字符串，客户端按当前计划和代次恢复重试命令。分析、审核、处理及失败允许取消。提交中的取消返回 `import_job_not_ready`。取消删除暂存正文并保留已提交结果，完成、已取消及过期任务返回原状态。

targets 每项为 `{targetKey, existingCollectionId}` 或 `{targetKey, newCollectionSpec:{name, slug, requestKey}}`。targetKey 为非空字符串，两个 ID 和 requestKey 为 UUID。跳过项不进入数组。已有集合核对社区和权限，新建仅保存规格。改选递增 planRevision。Phoenix 生成权威 Plan，Node 保存同一份不可变 Preview。M3.2 补充来源映射、基线和决定，M3.3 才执行单元写入。

## 可靠派发

Event Hub scope `:doc_import`，事件 `:doc_import_requested` v1，监听键 `:doc_import_dispatch`。E 提供 `GroupherServer.CMS.Import.Dispatch.publish(payload)`，在事务内登记 Event Hub Outbox，返回 tagged tuple，失败必须回滚。payload 为 atom 键的标量 map，`%{job_id: uuid, phase: "analyze", attempt: positive_integer, plan_revision: 0, unit_id: ""}`。单元任务 phase 为 "apply"，plan_revision 为正整数，unit_id 为 UUID。事件身份取全部五个字段，operation_ref 用 job_id，suboperation_ref 用实例 ID。仅 Event Hub 消费者可发起派发。

消费者 POST `/internal/import/dispatch` 至 Worker，服务 audience `worker:import-api`，scope `import:dispatch`。JSON 使用 camelCase。分析键 `{jobId,phase,attempt}`，单元键追加 `planRevision,unitId`。分析时省略后两项。实例 ID 为 `import-{jobId}-{phase}-{attempt}`，单元追加 `-{planRevision}-{unitId}`。先按 ID 查找或创建，丢响应按原键接续，重复派发返回同一 `{instanceId}`。事件及派发不传正文、凭据、来源地址或权限。

## 执行期限与手动重试

Phoenix 在登记尝试时开始计时。分析和每个应用单元各自从 Attempt 的 UTC `inserted_at` 起算，排队和领取耗时均计入。有效截止取阶段期限与 Job 的 `expires_at` 中较早者。Job 自创建起有效一小时，重试沿用原截止时间。预览事件没有执行尝试，按既有投递规则处理。

| 阶段         | 配置项            |  默认值 |
| ------------ | ----------------- | ------: |
| 分析         | `analyze_seconds` |  900 秒 |
| 每个应用单元 | `apply_seconds`   | 1200 秒 |

配置为 `:groupher_server` 下的 `:docs_import_execution`，两项均为正整数秒。期限按当前配置计算，调整前先排空在途任务，再统一更新所有节点。领取响应的 `expiresAt` 为有效截止。到点即拒绝尚未完成的旧尝试继续写入，返回 `import_attempt_stale`。已保存的有效回执仍按原意图核对。

现有定时对账每分钟从有效任务的到期尝试中轮换一批，按更新时间和 ID 排序，每轮最多 32 项。尾批不足时从头补齐，单项拒绝不阻断其他项。到期项直接按本地期限裁决。未到期尝试另按五个分片轮换，每轮最多远端查询十项。远端请求跨越截止时再次检查期限。到期后在锁内核实当前尝试、计划版本、执行单元、权限、连接、任务有效期和业务回执。若仍未完成且 Job 有效，封存该尝试并记录 `import_execution_timeout`。远端仍在运行、已领取但状态未知、显示完成却没有业务回执，或状态请求失败，均不能延长期限。已完成结果优先保留。Job 已过期时按过期处理，禁止重试。

超时封存复核当前授权。连接失效或权限被撤销时拒绝封存，不开放重试。单元还要核对新建集合权限和仍有效目标的来源文章权限。目标归档、版本变化或映射漂移本身不阻止超时结算。用户重试时重新校验冻结计划、目标和映射，发生漂移时拒绝沿用旧计划，须重新审核。

重试入口取决于对账后的任务投影。轮换间隔、积压和其他单元仍在执行都可能延后入口出现。任务进入可重试失败后，用户调用 `retryDocImport`，以新命令登记新尝试。分析失败重试分析，执行失败仅重试失败单元，已成功的单元保留。相同命令重放沿用原结果。对账只负责核查和封存。

[期限计算](../../../backend/api/lib/groupher_server/cms/import/model/job/attempt.ex) · [对账](../../../backend/api/lib/groupher_server/cms/import/reconciliation.ex) · [分析尝试](../../../backend/api/lib/groupher_server/cms/import/attempts.ex) · [执行单元](../../../backend/api/lib/groupher_server/cms/import/units.ex) · [分析回归](../../../backend/api/test/groupher_server/cms/import/reconciliation_test.exs) · [单元回归](../../../backend/api/test/groupher_server/cms/import/cross_community_roundtrip_test.exs)

跨集合重试时，内部地址反解使用冻结计划的全部目标及同一任务此前已完成的目标。按集合和节点定位，核对来源正文身份和授权。对比冻结事实时只检查本次重试单元的目标，提交时只比较当前单元实际操作的位置。已成功目标提供引用上下文，保留原回执。失败目标的草稿、目录版本、映射或受众被外部修改时，拒绝重试旧计划，返回 `import_intent_conflict`。需要重新审核剩余范围。[反解范围](../../../backend/api/lib/groupher_server/cms/import/mappings.ex) · [确认复核](../../../backend/api/lib/groupher_server/cms/import/confirmation.ex)

## Worker 回调

Worker 以 audience `phoenix:import-api`、scope `import:write` 调用 Phoenix。所有 POST 请求体展开上述键，附加 instanceId。服务端按 jobId 恢复社区和 actor，核验服务身份、当前权限、有效期、阶段和尝试。业务函数参数为 `(principal, input)`，input 为 snake_case map，phase 为字符串。

| 路径                      | CMS 函数            | 附加字段及结果                                                                                                                                                                                                                                             |
| ------------------------- | ------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| /internal/import/claim    | claim_doc_import    | 返回 `{claimed, source, expiresAt}`，首次领取及同一服务 subject、同一实例重试均返回相同的 claimed=true、source 和 expiresAt。服务 token 可轮换，subject 须稳定。其他主体或实例拒绝。由确定性 Workflow 实例独占执行，领取重试只恢复凭据，不能再次启动工作。 |
| /internal/import/complete | complete_doc_import | 分析提交 datasetRef、datasetDigest、completionProof、sourceRevision。返回 Job projection。                                                                                                                                                                 |
| /internal/import/fail     | fail_doc_import     | 提交 errorCode、retryable，返回 Job projection。                                                                                                                                                                                                           |

datasetRef 为不可变产物引用，datasetDigest 为 SHA-256 小写十六进制，sourceRevision 为实际提交或归档摘要。completionProof 为字符串，使用双方共享的服务密钥对 UTF-8 `[instanceId, datasetRef, datasetDigest, sourceRevision]` 的紧凑 JSON 数组做 HMAC-SHA256，输出小写十六进制。密钥配置名 `IMPORT_COMPLETION_SECRET`，仅服务端持有。重复完成必须核对原凭据，异摘要拒绝。失败回调重放仅接受原错误码及重试资格。终态只返回已保存结果，不能再次推进行为。旧尝试不能写入，未知尝试记录待核查。完成回调只接受分析产物，后续单元提交走 M3.3 的领域事务。

服务响应成功 HTTP 200，错误 `{errorCode, retryable}`。输入错误 400 `import_input_invalid`，服务身份错误 401 `import_service_principal_invalid`，撤权 403 `import_forbidden`，不存在或越权 404 `import_job_not_found`，未知尝试 409 `import_attempt_unknown`，旧尝试、取消、过期 409 `import_attempt_stale`，异意图 409 `import_intent_conflict`，状态不允许 409 `import_job_not_ready`，凭据错误 409 `import_proof_invalid`，配额 429 `import_quota_exceeded`。业务错误用同名 atom 或现有 CMS ErrorCat，Web 映射外部代码。调度暂时不可用返回 503 `import_dispatch_unavailable`。
