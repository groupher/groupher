# M3.2 来源、计划和同步合同

本批接续 [调度合同](dispatch.md)。外部 JSON 使用 camelCase，CMS 参数顶层使用 atom snake_case。清单和 Plan 内部为 JSON 字符串键，保留原始键名。时间以 UTC 表示。摘要均为 SHA-256 小写十六进制。所有业务函数返回 tagged tuple。

## A 与 G 的服务入口

沿用 `phoenix:import-api`、`import:write`。分析完成 POST `/internal/import/complete`，仍用 `CMS.complete_doc_import(principal, input)`。在 M3.1 既有字段外增加 **manifest** 字符串，内容为 Worker 存入 R2 的原始 UTF-8 JSON 字节，最大 2 MiB。datasetRef 固定 `import/previews/{instanceId}/dataset/manifest.json`，datasetDigest 对 manifest 原字节计算，completionProof 仍签 `[instanceId,datasetRef,datasetDigest,sourceRevision]`。GitHub sourceRevision 为 40 位提交，归档为 64 位原始字节摘要。Phoenix 核对实例、授权、凭据、清单摘要、来源及键唯一性，成功后同事务冻结清单与 Job。异文重放拒绝。

清单为 `{schemaVersion:2,source:{platform,revision,repo,branch,contentRoot},parserVersion,codecVersion,collections,contents,assets,diagnostics}`。归档 source 用 `{platform:"archive",revision,sourceKey}`。collections 用原生 v2 的集合导航形状 `{sourceCollectionKey,title,slug,tabs,pins}`，GitHub 默认一组。contents 每项 `{contentKey,title,bodyRef,sourceDigest,normalizedContentDigest,links,assetKeys}`，bodyRef 为相对清单目录的不可变正文引用，sourceDigest 为原始字节摘要，normalizedContentDigest 为同一 codecVersion 下去临时 ID 的规范富文本摘要。links 为 `{sourceCollectionKey,nodeKey,contentKey}` 或 `{contentKey}`，assets 为 `{assetKey,path,digest}`。diagnostics 为数组。正文、资源字节只存 R2。归档清单另含 nativeManifestDigest，绑定原包 manifest.json 的 SHA-256。Phoenix 在事务外从 Worker 逐文件取回原始字节，先读 manifest.json，再按其 contents、assets 的路径读取。POST /internal/import/package-file，audience worker:import-api，scope import:dispatch，JSON 为 {jobId,phase:"analyze",attempt,instanceId,path}，返回原始字节 application/octet-stream。Worker 固定到当前实例已解包的专属目录，只允许清单引用的安全路径。单文件上限 10 MiB，合计 100 MiB，最多 5000 个文件。Phoenix 调用 NativePackage.validate/1 并核对来源、集合、正文与资源摘要。原始字节只用于校验，应用阻断合并到 Plan conflicts。路径、标题及 slug 不用作长期身份。GitHub 无稳定身份时须用 content 对象的 identity 字段标明 unresolved，禁止推断更名或共享。

归档上传由 Worker 在已授权上传后 POST `/internal/import/archive`，调用 `CMS.register_doc_import_archive(principal, input)`。请求 `{communityId,actorId,sourceKey,artifactRef,digest,expiresAt,proof}`，前两项为正整数，artifactRef 为 `import/uploads/{uuid}.zip`，expiresAt 为 UTC ISO 字符串，proof 使用 IMPORT_COMPLETION_SECRET 对紧凑 JSON 数组 `["archive",communityId,actorId,sourceKey,artifactRef,digest,expiresAt]` 计算 HMAC-SHA256。Phoenix 复核授权并登记有期限的不可变记录。发起时 source 为 `{platform:"archive",sourceKey,artifactRef}`，只允许同操作者、同社区、同来源且未过期的上传。领取时附加 digest，Worker 再验归档字节。包内 sourceKey 不授予权限。

## G 与 F 的登录入口

沿用 dispatch.md 的 start、importJob、cancel、retry、selectDocImportTargets。importJob 增加 `sourceCollections`、`plan`，后者为 JSON 或 null。目标新增 `sourceCollectionKeys` 字符串数组，指明合入该目标的来源集合，未选集合跳过。既有集合和新建规格仍二选一。映射选项 `decisions` 为数组。正文决定使用 `{targetKey,contentKey,action}`，action 为 `keepLocal`、`useSource`、`skip`、`independentCopy`、`share`，以及下述原映射确认动作。导航决定使用 `{targetKey,sourceCollectionKey,nodeKey,action}`，仅允许 `keepLocal` 或 `useSource`。同一条决定只能使用一种定位，正文键与导航键互斥。页面的正文和导航可分别决定，导航选择不覆盖正文选择。选择只提交稳定键，不能提交树、正文、授权或基线。每次提交带当前 planRevision，旧版返回 import_intent_conflict。CMS 调用 `select_doc_import_targets(community,job_id,actor,%{plan_revision: revision,targets: targets,decisions: decisions})`。改选后重算未完成内容；成功单元保留。M3.3 确认使用 confirmDocImport，CMS.confirm_doc_import(community, job_id, actor, %{plan_revision: integer, command_id: uuid, decisions: list})，委托 CMS.Import.Confirmation.confirm/4。返回 Job projection，同命令同意图恢复，预览冲突、不同决定或旧版拒绝。

GitHub 原映射仅在操作标记 `mappingConfirmation: true` 时可选。Phoenix 比对前后计划中的唯一页面、同一来源连接、目标集合、节点、正文、已有文章及授权绑定。首次只提交 `confirmMapping`，重新比较基线、来源与本地状态。若上一版已确认且该操作仍有三方冲突、共享受众或保留状态变化，用户才可分别选择 `confirmMappingKeepLocal` 或 `confirmMappingUseSource`。撤销时从 decisions 移除该决定。提交时重新核验权限和冻结事实。路径相同不能代替身份确认。[计划校验](../../../backend/api/lib/groupher_server/cms/import/plans.ex)

对账由 CMS.Import.Reconciliation 处理。原实例终止、派发耗尽或尝试到期时，调用 CMS.Import.Attempts.exhaust(key, code)。key 为事件的五个 atom 键，code 为 import_dispatch_unavailable、import_workflow_failed 或 import_execution_timeout。分析和应用单元各自复核当前尝试、权限及业务回执。失败后由用户以新命令重试，跨集合地址按完整目标范围反解，只比较重试单元的冻结事实。详见[执行期限与手动重试](dispatch.md#执行期限与手动重试)。

## I 的纯函数

`GroupherServer.CMS.Import.Planning.build(input)` 返回 `{:ok, plan} | {:error, reason}`。input 是字符串键 map，字段 `dataset` 为已核验清单，`targets` 为外部形状数组，`decisions` 为外部形状数组，`bindings` 为持久映射与当前目标事实数组，`completedUnits` 为已提交单元数组。每项 binding 为 `{targetKey,sourceCollectionKey,nodeKey,contentKey,articleId,treeNodeId,base,local,audienceDigest,authorized,retained}`，缺失值为 null。base 与 local 使用 `{normalizedContentDigest,navigationDigest,codecVersion,contentVersionRef}`。新目标无映射，bindings 为空。Plan 返回 `{targets,units,operations,conflicts,decisions}`。units 每项 `{unitId,targetKeys,dependencies}`，unitId 为稳定 UUID，dependencies 为 {fromTargetKey,toTargetKey,kind,key} 的硬边数组。operations 每项 `{targetKey,sourceCollectionKey,nodeKey,contentKey,operation,decision}`。正文操作带 contentIdentity、contentDecision、navigationDecision。未解析引用、矛盾写入及缺失基线形成明确冲突。仅显式共享的正文按源键去重，独立副本须有独立内容身份。不得从路径猜镜像。

## J 的执行交接

Phoenix 在锁内生成并保存不可变 Plan，绑定 jobId、planRevision、datasetDigest、目标和决定。Worker 在 `/internal/import/plan` 以服务身份提交 `{jobId,planRevision}`，调用 `CMS.doc_import_plan(principal,input)`，返回已冻结的 plan、payload、planDigest 和 datasetRef。payload 为不可变原始 JSON 字符串，planDigest 覆盖 payload 原字节，Node 保存同一份 Preview。执行读取服务端版本，过期、撤权或旧版拒绝。Writer 在单元事务中调用 `CMS.Import.Mappings.commit(job, rows)`，其中 rows 每项为 `%{collection_id,source_collection_key,node_key,node_type,tree_node_id,content_key,article_id,baseline}`。baseline 含 `sourceRevision,sourceDigest,localDigest,normalizedContentDigest,contentVersionRef,navigationDigest,codecVersion,assetDigests,baseRef`。只在实际同步或核实等价后推进。保留决定单独记录来源、映射、Base、双方摘要、算法及共享受众，任一变化重新提示。映射按连接和目标隔离，独立副本保留来源追踪。

M3.3 由协调层调用 CMS.DocTree.Workflows.Import.UnitWriter.run(job, actor, operation_ref, unit)。unit 包含 targets、contents、mappings。目标带已锁定的 community、queue、rows 和完整目标草稿 nodes，正文按 article_id 去重，带 community、attrs、state，新建时 state 为 nil。Writer 返回 {:ok, %{articles: ..., collections: ..., mappings: ...}}。协调层负责锁、授权、版本复核及回滚。

### 导航重导与共享覆盖

目录比较按稳定映射定位父节点和同级顺序。来源顺序先按 Group 前置、Page 与 Link 保持相对次序规范化。写入时保留目标已有节点，Pin 单独排序。重导须以同一位置语义比较上次同步、来源和本地。已有无关节点造成的物理索引变化不能单独触发更新。用户实际移动、重排或修改可见性时仍须识别变化。原样重导应保留目标节点、正文、版本及映射。

已有正文同时出现在多个集合时，计划以 `shared` 标识共享风险，受众摘要留在服务端。隐藏位置也参与风险判断。覆盖须明确选择使用来源，取消或保留本地不得覆盖。受众变化后重新审核，未授权的位置只保留风险提示，禁止泄露集合名、路径或身份。[导航](../../../backend/api/lib/groupher_server/cms/import/planning/navigation.ex) · [映射与受众](../../../backend/api/lib/groupher_server/cms/import/bindings.ex)

来源错误在每次换版后按新计划投影。可定位的正文错误返回 code、path、targetKey、sourceCollectionKey、nodeKey、contentKey、unitId 和 resolution=skip。原生图片错误使用 Phoenix 校验过的原包正文路径和内容键，按位置去重。只跳过对应目标中的该页，其余依赖照常重算。未知错误、导航歧义和缺失定位返回 resolution=fixSource，身份字段为空，禁止通过跳过解除。path 仅展示安全相对路径，不回传原始错误消息、URL 或对象引用。警告不阻断。确认仍需清除所有冲突。

### M2 历史映射待复核

增量迁移 20261229132000 为每条旧映射登记一项待复核记录，保留原始连接、外部引用、文章和历史摘要。M2 的外部路径、旧摘要及默认连接键无法证明 v2 来源身份、导航位置或可恢复 Base。禁止凭这些字段生成新映射。GitHub 仓库名按已验证的大小写规范化匹配。同社区、同集合、同平台和同来源记录存在待复核项时，计划返回 legacyMappingReview，resolution 为 reviewMapping，目标和单元可定位。更换分支、根目录、跳过页面或改用独立副本均不能解除该集合的阻断。提交锁内再次核对。独立集合和其他来源不受影响。

切换前须核对原记录与待复核记录一一对应。未确认来源、节点、正文及基线的记录保留隔离，不能作为同步成功。处置时须逐项确认可信来源、目标位置、文章与恢复证据，必要时重新评审明确决定。不能证明历史身份时，只允许有权人员明确解除单条旧映射。解除不生成新映射或基线。

维护入口 CMS.review_doc_import_mapping(community, actor, %{collection_id: collection_id, legacy_mapping_id: id}) 返回 {:ok, %{evidence: facts, evidence_digest: digest}}。管理人员核对来源、旧摘要、目标、文章、当前绑定和版本后，使用 CMS.detach_doc_import_mapping(community, actor, input)。input 在原选择上增加 action: :detach、command_id、evidence_digest 和非空 reason。要求社区导入、队列配置及文章 read_draft 和 edit 权限。仅允许在当前有效集合中按原记录解除。迁移 20261229133000 只建立审计表，解除事务写入一条回执，原映射和文章保留。命令重放重新授权，返回首次回执。更换证据、理由或对应记录均拒绝。已冻结的阻断计划须重新生成，不能通过重放旧计划提交。
