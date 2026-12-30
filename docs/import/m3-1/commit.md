# M3.3 单元提交合同

承接 [计划](plan.md) 和 [暂存](staging.md)。每个单元在 Phoenix 的一个事务中应用，服务调用不携带目标、正文、权限或用户决定。

## 服务入口

`CMS.DocTree.Workflows.Import.apply(principal, input)` 接收 `ServicePrincipal` 和与 resume 相同的八个 atom 键 `job_id, phase, plan_revision, unit_id, attempt, instance_id, plan_digest, dataset_digest`。phase 为 "apply"。先校验服务主体，使用 `Repo.transact_result/1`。成功返回 `{:ok, receipt}`，失败返回 `{:error, reason}`。receipt 采用字符串键，包含 jobId、planRevision、unitId、attempt、commandId、collections、articles。collections 按 targetKey 映射至 collectionId、treeRevision，articles 按 articleId 映射至 workingCopyId、revision。重放返回同一份保存结果，不重新写入。

## C 组接口

以下函数只在调用方事务内运行，返回 tagged tuple。

- `CMS.Import.Jobs.lock_unit(principal, input)` 先核验 Job、Attempt、操作者、连接、领取主体、实例、版本、摘要和有效期。按 Job、Attempt、目标顺序加锁。匹配已完成单元返回 `{:ok, {:replay, receipt}}`。新提交返回 `{:ok, %{job: job, attempt: attempt, actor: actor, community: community, dataset: dataset, plan: plan, unit: unit, targets: targets}}`。dataset、plan 和 unit 为冻结 JSON，unit 为 plan.units 中对应项，targets 是本单元的 Job.Target 列表。新目标 target.new_collection_spec 为字符串键 map，含 name、slug、requestKey。已有目标 target.target_revision 为十进制树版本字符串。冲突、陈旧、未领取和取消拒绝执行。
- `CMS.Import.Mappings.lock_unit(job, targets, operations)` 以已选定 collection_id 及 sourceCollectionKey、nodeKey 批量锁定原映射，核对冻结映射和本地基线。返回 `{:ok, bindings}`，bindings 按 `{targetKey, sourceCollectionKey, nodeKey}` 索引，值为 plan.md 中的 binding，未映射项缺键。绑定的 contentVersionRef 用 `workingCopyId:revision`，无 D 时为当前公开快照 ID。拒绝映射漂移。新集合没有原映射。
- `CMS.Import.Mappings.commit(job, rows)` 沿用 plan.md。仅提交实际同步和核实等价行。node_type 为字符串，非正文节点 content_key、article_id 为空。保留凭据独立存储。
- `CMS.Import.Jobs.finish_unit(locked, receipt)` 接收 lock_unit 的结果 map，targets 已替换为包含实际 collection_id 的目标。保存新目标关联、单元回执及保留凭据，消费当前单元暂存，完成 Attempt 并原子更新 Job 进度。只在全部单元成功后完成 Job。若有下一次调度，随事务调用 Dispatch.publish。返回 `{:ok, receipt}`。

## H 组暂存

`CMS.Import.Staging.lock_ready(job, attempt)` 按内容键锁定当前计划、单元的完整 Item 集合及对应 Body。核实来源与结果摘要、正文完整性和容量，失败、跳过、缺项、重复或未就绪时拒绝整个单元。返回 `{:ok, %{content_key => body_bag}}`，BodyBag 使用 Publisher JSON 字符串键。无正文单元返回空 map。

## 领域提交

按 Job、Attempt、目标、暂存、集合、队列、草稿节点、Article、绑定和默认副本顺序锁定。同类资源按稳定 ID 排序。锁后复查授权、版本、映射、正文归属和目标身份。新集合仅在本次事务创建。相同 contentIdentity 分配一个 Article，独立副本单独分配。共享文章在不同集合只写一次 D。只写草稿和来源映射，保留 Q、公开头及已发布目录。调用 `UnitWriter.run(job, actor, operation_ref, unit)`，operation_ref 由 jobId、planRevision、unitId 和 commandId 确定，避免同一确认命令的独立单元共享事件身份，输入与输出沿用 plan.md。任一错误回滚当前单元；其他已完成单元保留。

## 预分配身份与链接

Phoenix 在 Plans.save 中为每个新节点冻结 plannedNodeId，为每个新正文按 contentIdentity 分配 plannedArticleId。已有节点与文章分别使用 treeNodeId 和 articleId。共享正文复用同一 plannedArticleId，独立副本分别分配。所有 ID 在本计划版本内固定，首次提交由 Materialize 使用冻结身份，禁止重新生成。节点预分配只存计划，不创建集合、文章、绑定或公开编号。

领取返回 `references[contentKey] = {sourceCollectionKey, links, assets}`。G 原样传递动态 contentKey 和 assetKey，保留大小写、下划线及其他合法字符。links 每项为 `{sourceCollectionKey, nodeKey, contentKey, href}`，仅含已授权的目标。A 根据来源定位重写正文，L 在单元事务中按相同定位生成导航 Link 和 Pin，复核目标、受众、集合归属和冻结身份。

图片先通过 POST /internal/import/assets 上传，x-import-asset 绑定单元执行键及 targetKey、contentKey、assetKey，原始二进制请求体不超过 10 MiB。服务端返回 {assetKey,assetPublicRef,digest,sizeBytes}。Worker 核对摘要与身份后将 assetPublicRef 填入本正文 references.assets，再构建 BodyBag。领取重试可读取已暂存引用。提交核对同一授权、资源摘要、正文引用和目标绑定，禁止用外部 URL 替代。

## 稳定节点定位与导出

文档的稳定定位为 `/{community}/doc?collection={collectionSlug}&node={treeNodeId}`，slug 取实际目标集合的 slug，新建时取冻结规格 slug。每段分别按 UTF-8 百分号编码，node 是逻辑节点 ID，禁止用数据库行 ID、未分配的 innerId 或源路径替代。只解析同一社区和已选定目标，显式目标不存在、归档、不可读、未公开或重复时拒绝。F 的 Community 入口按显式集合读取已授权的公开树，按 node 匹配唯一可见 Page，使用该页公开 href 导航并保留 collection。节点未发布、已撤下、隐藏或无权时返回 404，禁止回退默认集合。A 重建正文时保留原有锚点。H 导出时按同一集合与节点反向定位原生目标并保留锚点，外部依赖沿用 export.md。自定义域名沿现有社区路径规则处理。

C 的冻结操作已有 treeNodeId 时沿用。新节点 ID 取冻结的 plannedNodeId。Writer 在同一事务内核实来源、目标和 Article。A 的正文重建使用领取结果，链接必须由冻结目标唯一解析。原生 target 指定 sourceCollectionKey 和 nodeKey 时精确匹配，若还带 contentKey 必须一致。仅有 contentKey 时先取引用者所在来源集合内的唯一有效位置。该集合没有候选时，才允许全局唯一且已授权的位置。多候选、撤权或显式定位不匹配均拒绝。Pin 用所在来源集合的 nodeKey 指向 Page，挂在该页所属 Tab，按 pins 顺序排列；已有 Pin 按所属 Tab 和稳定地址保留 ID，新 Pin 的 ID 为紧凑 JSON 数组 `[plannedNodeId,"pin"]` 的 SHA-256 小写十六进制摘要。Pin 使用同一个稳定地址。

提交前需从授权计划取回目标 slug 和已映射 treeNodeId。A 应先确认资源身份、读取稳定 assetPublicRef 再生成 BodyBag。正文内部链接与目录 Link、Pin 的目标必须与锁后复核一致；未确认的跨单元引用不允许使用猜测地址。C 的执行目标必须携带已授权的集合 slug，或从集合表批量读取。受限目标不能通过地址推断新权限。
