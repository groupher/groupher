# Docs

> 状态：current

成员实践如何进入官方指南，见[内容体系](../../product/content.md)与[待讨论的衍生关系](../../ideas/content-evolution.md)。

## 选择集合

以下说明对应当前工作树的本地实现。一个 Community 可以有多个 Collection，每个集合保留 Tab、Group、Page、Link 与 Pin 结构，分别管理目录、Covers、发布队列、审批、历史和导入。Page 引用 Article。同一 Article 在所有位置共用默认工作副本和当前公开版本，队列候选按集合隔离。

1. 新社区在创建事务内初始化标题为 `Docs`、slug 为 `docs` 的默认集合。入口通过 `docsCollections(community)` 获取 `defaultCollectionId` 和可选集合。URL 的 `?collection=cloud` 指定 slug，仅缺省时解析默认指向。
2. 树、Covers 和队列请求传 `collectionId`。导入任务按社区创建，选择已有目标时显式传集合 ID。仅凭社区或队列版本号不能确定集合。指定目标不存在、跨社区或已归档时拒绝请求。切换默认入口保留原集合的队列与历史。
3. [集合解析](../../../backend/api/lib/groupher_server/cms/docs/collections.ex)在已授权社区上附加本次操作的集合 ID。写入复核 Gate 返回的社区及集合。集合 ID 进入命令指纹和回执。社区级展示设置只更新一次，并按集合 ID 顺序锁定所有有效队列，分别推进展示版本。
4. 公开内容取 Article 当前公开头。新封存的历史树固定每个正式页面当时的快照，包含仅引用已有正文的页面。未发布的队列候选只通过相应队列的受权入口访问。

[同社区双集合用例](../../../backend/api/test/groupher_server/cms/doc_tree/collection_isolation_test.exs) · [历史范围用例](../../../backend/api/test/groupher_server/cms/doc_tree/snapshot_scope_test.exs) · [迁移和恢复](roadmap/architecture/migration.md)

### M2 本地浏览器验收

在独立开发环境的 `/home` 社区，管理员将 Docs 的 Desktop / Install / Quick start 镜像到 Cloud 的 Cloud guide / Setup。首次发布 Cloud 时，确认框列出两个集合。取消后队列保留 3 项，匿名访问仍返回 404。确认后两个入口均显示 `Desktop install v1`。

在 Docs 编辑并保存 v2，刷新后编辑器保留 v2，两个匿名入口仍显示 v1。切换到 Cloud 可见共享草稿，队列仍为空。Docs 的 1 项候选经确认发布后，两个匿名入口刷新均显示 v2，各自保留原目录。

将默认集合从 Docs 改为 Cloud 再改回 Docs，省略 `collection` 的编辑器和访客入口随之切换。未知 slug 返回 404。

模拟页面离开时，本地副本写入 IndexedDB。刷新后点击 `Restore local copy`，编辑器立即显示恢复文字，自动保存并刷新后仍保留。此时两个匿名入口仍只显示已发布的 v2。显式恢复会重新挂载正文编辑器，普通输入和自动保存保持同一编辑器节点。另一次验证中，点击 `Discard local copy` 后本地副本清空，服务端正文保留。

### 公开节点和快捷入口

社区页面通过 `/{community}/doc?collection={slug}&node={nodeId}` 定位正式页面。服务端先解析集合，再用 `docPublicNode` 验证节点和访问权限。未列出（`unlisted`）的 Page 可通过授权的直接链接打开。隐藏（`hidden`）、未发布或已撤下的页面不能通过该入口读取。Pin 是 Tab 下的快捷入口，首页和文章页均可使用。改变集合或节点时重新核对权限，失效入口返回 404。[社区读取](../../../frontend/community/src/server/community.ts) · [公开节点和工作区标记测试](../../../backend/api/test/groupher_server_web/query/cms/docs_collections_test.exs)

## 管理集合

在 Workspace 的文档编辑、封面或导入页面选择集合。具备 `doc.queue.configure` 权限的用户可以创建集合或将当前集合设为默认。创建后保留当前页面，避免丢失编辑。集合 slug 在社区内唯一，由小写字母、数字和连字符组成，最长 64 个字符。

- `createDocsCollection` 传社区、标题、slug 和命令 ID。`setDefaultDocsCollection` 传社区、目标集合 ID 和命令 ID。两条命令都在写入事务内登记导航缓存失效，重试复核权限并恢复原结果。
- 对外的 `docsCollections` 与目录、封面共用现有 `doc.read` 授权和社区范围。只返回有效集合的 ID、名称、slug 与默认指向，不含队列或未发布内容。集合名称会展示给能访问社区公开文档的访客，创建时不要填写保密信息。

[集合管理与访客查询用例](../../../backend/api/test/groupher_server_web/query/cms/docs_collections_test.exs)

## 共同编辑和镜像

共同作者在同一篇 Article 上协作。读默认草稿需要 `article.read_draft`，创建或保存还需要 `article.update`。保存校验副本 ID 与 revision。撤权后重新读取、保存或重放命令都要重新授权。队列候选、审批、发布和历史分别执行原有准入。详见[共同作者测试](../../../backend/api/test/groupher_server/cms/doc_tree/coauthor_queue_access_test.exs)。

在目标 Group 菜单选择「镜像现有页面」，选择来源社区、集合和已发布页面。两侧需要队列写权限，来源还要具备文章镜像权限。目标集合内同一文章只能有一个正式位置，更多入口使用 Link。新位置只产生目录变更，首次在目标社区使用时建立绑定和编号，不创建正文副本。发布前访客不能通过目标路径读取。[镜像命令测试](../../../backend/api/test/groupher_server/cms/docs/commands/mirror_page_test.exs)

发布前通过 `docsImpact` 读取受影响的共享文章和允许查看的位置。已有公开镜像和发布后新增的公开位置分别提示。取消不提交。用户确认时将 `impactToken` 与队列版本一起提交。锁后重新计算范围，若返回 4590，保留队列并重新预览，等待再次确认。确认不会扩大附件权限，也不会代替审批。指定 `articleIds` 的查询只用于展示，不生成发布凭据。[受众确认测试](../../../backend/api/test/groupher_server/cms/docs/impact_test.exs)

## 共享文档导入

社区级 Job 可选择多个目标。每个目标明确绑定已有集合或新建规格。预览显示共享正文、受众、目录顺序和冲突。仅明确选择共享时复用正文。应用按硬依赖分组提交草稿，重新核对授权、版本和受众。换版保留已提交单元的回执，重算剩余依赖。位置或权限变化须重新预览。发布仍需走集合队列和受众确认。[导入指南](../../import/README.md) · [导入回归](../../../backend/api/test/groupher_server/cms/import_flow_test.exs)

### 来源管理与三方比较

通过 `docImportSources` 查看当前操作者可访问的来源及集合映射。最近同步时间和来源版本取自成功任务，正文全部跳过时也会更新。GitHub 来源可检查更新或调整映射，原生归档须重新授权上传。断开连接要求队列配置权限，携带来源版本和命令 ID。在途任务阻止断开，停用后保留历史和已导入文档。[来源管理](../../../frontend/core/unit/DsbThread/CMS/Docs/Import/SourceManager.tsx) · [来源授权与重放](../../../backend/api/test/groupher_server/cms/import/job_dispatch_test.exs)

计划按正文、导航和资源展示基线、来源、本地三侧摘要。展开单项差异时，`docImportDifference` 按任务、计划版本和来源位置定位操作。Phoenix 在读取前后复核权限及版本，Worker 只返回受限正文片段。旧基线缺少证据或对象已失效时显示不可用。正文和导航分别推进基线，保留本地正文时仍可同步目录。[详情组件](../../../frontend/core/unit/DsbThread/CMS/Docs/Import/Difference.tsx) · [读取逻辑](../../../backend/api/lib/groupher_server/cms/import/difference.ex) · [接口回归](../../../backend/api/test/groupher_server_web/query/cms/import_test.exs)

### 本地导入与发布复验

本地浏览器使用 B 包验证两篇独立 intro 和一篇共享 setup。首次发布后草稿树有 12 个节点，公开树只有 9 个，差集为一个 Link 和两个 Pin。目录变更需单独入队。修复后复验了两集合首页和文章页的 Pin 点击、未列出页面的图片及隐藏目标拒绝。

原重导任务因 Pin 身份变化失败，复验时已过期。使用同一草稿包发起新任务，原目标的 10 项操作均跳过，两个独立单元均成功。三篇正文的 ID、版本、摘要及四条映射保持一致。隔离库另行验证草稿包和公开包跨社区回环。公开包排除源社区私改，目标先写草稿，重导零新增，重新发布后再次导出并比较语义。验收位置和未完成范围见[架构记录](roadmap/architecture-refactor.md#本地复验与剩余范围) · [跨社区回环](../../../backend/api/test/groupher_server/cms/import/cross_community_roundtrip_test.exs)

## 发布与撤下

### 独立审批

只有队列预览和审批权限的成员可从 Workspace 的 `/{community}/doc/editor?collection={slug}` 进入当前集合的只读审批视图。先查看站点预览，再比较差异并批准当前队列版本。此视图不加载工作区编辑树，也不提供编辑、入队或发布操作。撤销 `doc.queue.preview` 后，即使仍有 `doc.queue.approve`，重新打开页面也会拒绝访问。审批和命令重放均复核两项权限。[入口授权](../../../frontend/workspace/src/server/doc-editor.ts) · [审批界面](../../../frontend/core/unit/DsbThread/CMS/Docs/ActionSnackbar/Publication/QueueReview.tsx) · [审批命令](../../../backend/api/lib/groupher_server/cms/doc_tree/commands/approve_queue.ex)

审批按锁定的队列副本批量冻结快照，逐篇记录文章与快照的对应关系。旧队列版本不能生成审批，失败时整批回滚。再次审批须基于当前版本重新查看差异。[批量冻结](../../../backend/api/lib/groupher_server/cms/doc_tree/publish/approval.ex) · [审批回归](../../../backend/api/test/groupher_server/cms/doc_tree/publish/approval_batch_test.exs)

### 目录入队、发布与撤下

仅发布目录变更时，工作区通过 `enqueueDocsNavigation` 提交集合、树版本、队列版本、节点 ID 和命令 ID。核对队列中的 `treeChanges`，确认目标已公开或随队列发布。隐藏或缺失的目标会阻断入队，保留原队列版本。[工作区调用](../../../frontend/core/unit/DsbThread/CMS/Docs/ActionSnackbar/Publish/usePublishQueue.ts) · [目录入队回归](../../../backend/api/test/groupher_server/cms/doc_tree/enqueue_navigation_test.exs)

发布队列时，Docs resolver 调用 `CMS.release_docs_queue`，公开导航随后从 `CMS.public_doc_tree` 读取。修改发布要核对队列 revision、公开树与选定的 Article Snapshot，以及事务回滚后的 Outbox。[发布和读取调用](../../../backend/api/lib/groupher_server_web/resolvers/cms/docs.ex) · [DocTree](../../../backend/api/lib/groupher_server/cms/doc_tree.ex) · [发布、重放与回滚测试](../../../backend/api/test/groupher_server/cms/doc_tree/release_effects_test.exs)

文档回收站列表、详情、成员分页、恢复和清理都按集合定位。GraphQL 的 `communityArticleTrashItems` 和 `communityArticleTrash` 同时服务普通文章，选择 `DOC` 时必须传 `collectionId`。同一文章可以在不同集合分别进入回收站，恢复一处不改变其他位置的公开头。两处都撤下后，清理同一社区的一份回收记录时仍保留另一份记录需要的绑定与工作副本。[并发与回收测试](../../../backend/api/test/groupher_server/cms/doc_tree/mirror_concurrency_test.exs)

撤下本集合的页面时，若同社区或其他社区的有效集合仍有该文章的绑定和公开 Page，保留全局公开头与生命周期。队列发布后仅清理没有其他队列或冲突引用的干净默认副本。见[双社区回归](../../../backend/api/test/groupher_server/cms/doc_tree/mirror_removal_test.exs)。

本目录记录 Docs 产品特有的 Tree、Snapshot、Cover、ID 和编辑模型。

- [`nested-group.md`](./nested-group.md)：递归导航与 Nested Group。
- [CMS 展示快照](../display-snapshot/README.md)：共享展示数据的刷新合同。Doc 发布选用的内容版本见 [Article](../article/README.md)。

集合管理、公共 Article 批量能力、导入与发布的实施边界见 [Docs 架构重构方案](roadmap/architecture-refactor.md)。单篇队列发布的历史样本见 [Doc 发布全链路 SQL 重构](roadmap/release-queue-sql.md)。

[演进记录索引](roadmap/README.md)
