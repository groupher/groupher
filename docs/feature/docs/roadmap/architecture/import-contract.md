# 多集合导入、同步和导出合同

> [Docs 架构重构方案](../architecture-refactor.md)的设计附件。以下为目标合同，现状和实测另行标注。

## 当前合同和目标合同

M2 引入目标集合。M3 的本地实现与验收进展见下节，后续各节保留目标合同。跨服务职责见[Import 架构重构](../../../../import/roadmap/import-architecture-refactor.md)，前端见[交互设计](../../../../import/roadmap/import-export-ux.md)，真实样本、规模和验收记录见[验收剧本](../../../../import/roadmap/import-export-acceptance.md)。

一个用户 Job 下面按目标间硬依赖的连通分量划分执行单元。每个单元绑定本次计划版本、来源摘要和目标集合列表。共享同一 Article 时复用内容键，独立导入同名文件不能合并身份。原生包携带版本化富文本、资源相对路径与引用，不可用 Markdown 有损往返代替原生验收。暂存批次可重试，目标事务保持原子。导出草稿权限在生成和下载时分别复核。

历史资料中的 [SourceTree](../../../../../backend/import/src/lib/import/threads/docs/contracts/sourceTree.ts) v2 和 [DocsDataset](../../../../../backend/import/src/lib/import/threads/docs/contracts/docsDataset.ts) v1 分别描述早期来源导航与预览产物。当前批量入口见[导入指南](../../../../import/README.md)，来源适配、原生包与产品导航各有自己的数据边界。

目标是让**来源、预览、计划、执行、恢复和导出都能定位集合**。外部框架保留自己的文件格式，由适配器生成标准来源集合。原生 JSON 直接表达 collections，单集合也使用长度为 1 的数组。没有依靠旧顶层 tabs 猜测默认集合的分支。

## 工作树实现与验收边界

- Workspace 支持公开 GitHub 仓库和原生 v2 ZIP。Phoenix 按登录人、社区、可信来源及命令登记 Job，保存版本化计划。Event Hub 派发尝试，Worker 领取后保存预览并暂存正文。用户改选、跳过或重审会生成新版本。旧尝试不能写入新版本，已提交单元保留回执。[计划](../../../../import/m3-1/plan.md) · [调度](../../../../import/m3-1/dispatch.md) · [换版回归](../../../../../backend/api/test/groupher_server/cms/import/confirmation_test.exs)
- [单元提交](../../../../../backend/api/lib/groupher_server/cms/doc_tree/workflows/import.ex)在同一事务内复核权限、目标树、文章、版本和映射，仅写草稿。共享正文只写一次，集合分别保留映射。正文和目录各自推进基线。改写链接和图片后以实际落库摘要判断本地变化，保留决定绑定提交后事实。出错回滚本单元，其他已完成单元保留。[重导与混合保留回归](../../../../../backend/api/test/groupher_server/cms/import/job_dispatch_test.exs)
- 预览明确显示同级 Group 前置后的顺序，保留同类节点的相对顺序。跳过页面时标出关联 Pin，重新计算剩余引用。显式节点必须匹配。仅有内容键时优先取引用者所在来源集合的唯一位置，无本地候选才允许全局唯一且已授权的位置。Pin 按稳定目标节点定位，换目标键不改变其身份。未列出页可按授权节点直达，隐藏目标拒绝公开跳转。[引用处理](../../../../../backend/api/lib/groupher_server/cms/doc_tree/workflows/import/references.ex) · [公开入口](../../README.md#公开节点和快捷入口)
- 仅可安全定位到唯一正文的页面级错误允许跳过。未知错误、导航歧义及安全问题仍阻断。警告与排除原因使用固定分类和安全相对路径。图片限受支持的独立 PNG 块。导出在生成和下载时重新授权，Markdown 为有损交付。[诊断投影](../../../../../backend/api/lib/groupher_server/cms/import/diagnostics.ex) · [图片限制](../../../../import/m3-1/images.md) · [导出](../../../../import/m3-1/export.md)
- 旧映射缺少可验证身份或可恢复基线时隔离待复核。同来源、同目标的写入受阻。获授权人员核对证据后可显式解除单条旧映射，保留原记录、文章和审计回执，重新生成计划。此流程未自动建立新的映射。[人工处置入口](../../../../../backend/api/lib/groupher_server/cms/import/mapping_detachment.ex) · [迁移与恢复](migration.md#本地增量与恢复复验)

本地 B 包已验证三篇正文、四个正式位置和共享图片，跨社区回环有隔离库回归。原重导任务过期后，以新任务重导原目标，十项操作均跳过。隔离样本 VitePress 59 篇分 15 批、Nextra 25 篇分 7 批，均完成发布。证据见 `.playwright/docs-m3-browser/README.md`、`.playwright/docs-m3-validation/coverage.md` 和 `.playwright/docs-m3-validation/q-samples3.log`。

复核时使用[原生 B 包](../../../../import/m3-0/a/README.md)和[跨社区回环测试](../../../../../backend/api/test/groupher_server/cms/import/cross_community_roundtrip_test.exs)。逐集合检查四个位置只对应三篇正文，核对共享页图片引用与互链。重导前后比较正文 ID、版本、摘要和映射，确认没有新增。公开快照错配和多篇同一收件人分别按[选版测试](../../../../../backend/api/test/groupher_server/cms/articles/doc_publication_batch_test.exs)和[发布副作用测试](../../../../../backend/api/test/groupher_server/cms/doc_tree/release_effects_test.exs)核对。

这些结果仅覆盖对应样本和运行条件。七类仓库的独立预期核对、完整浏览器流程、双提交同步、故障恢复、规模和真实切换仍按[验收剧本](../../../../import/roadmap/import-export-acceptance.md)逐项核验。初轮 `q-extra.log` 中两项失败均已在隔离库复验通过。

- 公开快照与正文错配时，整批拒绝，公开头、正文和修订保持一致。选版测试所在的 `q-batch.log` 共 31 项通过。
- 两篇文章同时新增同一收件人时，关系、凭据和事件按文章隔离，重放不产生重复记录。发布副作用测试所在的 `r-source.log` 共 19 项通过。

日志位于本地 `.playwright/docs-m3-validation/`。上述数量为各批次总数。

## v1 导航示例（仅作历史对照）

以下仅说明旧 nativePackage 导航解码样例，不作为 M3 输入合同，版本号独立于 SourceTree 和 Dataset。文件路径相对包根目录。示例中两个 intro 是不同来源对象，标题、文件名或 sourceId 局部相同都不意味着镜像。

```json
{
  "schemaVersion": 1,
  "collections": [
    {
      "key": "desktop",
      "title": "Desktop",
      "slug": "desktop",
      "tabs": [
        {
          "sourceId": "guide",
          "title": "使用指南",
          "groups": [
            {
              "sourceId": "install",
              "title": "安装",
              "pages": [
                {
                  "type": "page",
                  "sourceId": "intro",
                  "title": "快速开始",
                  "sourcePath": "desktop/intro.md"
                },
                {
                  "type": "group",
                  "sourceId": "advanced",
                  "title": "高级",
                  "pages": [
                    {
                      "type": "link",
                      "sourceId": "download",
                      "title": "下载",
                      "href": "https://example.org/download"
                    }
                  ]
                }
              ]
            }
          ]
        }
      ]
    },
    {
      "key": "cloud",
      "title": "Cloud",
      "slug": "cloud",
      "tabs": [
        {
          "sourceId": "guide",
          "title": "使用指南",
          "groups": [
            {
              "sourceId": "install",
              "title": "安装",
              "pages": [
                {
                  "type": "page",
                  "sourceId": "intro",
                  "title": "快速开始",
                  "sourcePath": "cloud/intro.md"
                }
              ]
            }
          ]
        }
      ]
    }
  ]
}
```

## M3 原生包 v2

以下是目标清单示意，摘要为占位值。M3.0 冻结机器 schema 和真实摘要夹具。包版本独立于 SourceTree、Dataset 及正文编码版本。单集合仍写 collections 数组。

```json
{
  "version": 2,
  "sourceKey": "product-manual",
  "scope": "draft",
  "contents": [
    {
      "contentKey": "setup",
      "codec": "plate-v1",
      "path": "content/setup.json",
      "digest": "<正文摘要>"
    }
  ],
  "assets": [{ "assetKey": "diagram", "path": "assets/setup.png", "digest": "<资源摘要>" }],
  "collections": [
    {
      "sourceCollectionKey": "desktop",
      "title": "Desktop",
      "slug": "desktop",
      "tabs": [
        {
          "nodeKey": "guide",
          "title": "指南",
          "groups": [
            {
              "nodeKey": "start",
              "title": "入门",
              "pages": [
                {
                  "nodeKey": "intro",
                  "type": "page",
                  "contentKey": "setup",
                  "title": "安装",
                  "hidden": false,
                  "unlisted": false
                },
                {
                  "nodeKey": "shortcut",
                  "type": "link",
                  "title": "安装说明",
                  "target": {
                    "sourceCollectionKey": "desktop",
                    "nodeKey": "intro",
                    "contentKey": "setup"
                  }
                }
              ]
            }
          ]
        }
      ],
      "pins": [{ "nodeKey": "intro" }]
    },
    {
      "sourceCollectionKey": "cloud",
      "title": "Cloud",
      "slug": "cloud",
      "tabs": [
        {
          "nodeKey": "guide",
          "title": "指南",
          "groups": [
            {
              "nodeKey": "start",
              "title": "入门",
              "pages": [
                { "nodeKey": "intro", "type": "page", "contentKey": "setup", "title": "环境准备" }
              ]
            }
          ]
        }
      ],
      "pins": []
    }
  ]
}
```

正文只存一次，正文内图片引用 assetKey，内部链接指向稳定的集合和节点键或明确的内容键。数组决定顺序，保留嵌套、Pin、导航标题覆盖、隐藏及未列出状态。一个集合内同一内容只有一个正式位置，第二位置用 Link，保留内容引用和导航目标。导入时按新目标重建链接，禁止固化原社区 URL。节点与内容指向不一致、目标不唯一、重复键、缺件、摘要不符或无法授权均在提交前诊断。目录父子环无效，正文相互链接允许先分配身份再解析。包内声明不能证明来源所有权。

草稿包固定草稿树和可编辑内容（有 D 取 D，否则取获授权的基线），公开包只取公开树和公开正文。两者均不迁移 Q、审批、历史和命令回执。导入一律落草稿，公开回环需在新社区重新入队、审批、发布后比较。

## 从文件到可编辑草稿

1. **解析来源。** 原生包、Markdown 目录、ZIP、Git、Docusaurus、Mintlify 等适配为 SourceCollection 列表，每项携带独立 SourceTree 和来源诊断。普通目录默认生成一个来源集合，允许用户在预览中拆分或指定目标。格式转换服务负责转 Markdown，导入服务完成 Plate 转换、链接与资源分析。单篇编辑器插入内容沿用独立入口。
2. **生成不可变产物。** Dataset 清单按来源集合引用树、正文、资源、摘要和诊断，公共附件按内容去重并保留授权范围。大文件留在 R2 等现有产物存储。限制文件数、解压体积、递归深度和资源类型，拒绝路径穿越、危险 URL、循环引用和缺失正文。记录解析器与 schema 版本。
3. **预览与目标选择。** 每个来源集合展示目标社区、新建或现有集合、插入位置、增改移删、跳过、冲突、镜像影响和资源问题。允许跳过整个来源集合。多源指向同一目标须显式合成一份无冲突计划。默认不因源文件消失删除本地内容。覆盖与删除逐项确认。
4. **锁定 ImportPlan。** 保存来源摘要、每个目标的 collection_id 或新建请求 key、目标树 revision、文章和副本基线、映射版本、资源清单和用户决定。计划绑定执行人和范围，执行时重新授权。预览后来源改变、目标被改、同名 slug 被抢占或权限撤销，拒绝受影响计划并要求重新预览。
5. **应用 ImportJob。** 按冻结的硬依赖分组，每组一个原子事务，复用公共创建、批量保存和树验证。正文及资源先分块暂存，最终事务校验摘要，写入 D、草稿树、来源映射与任务结果。新集合与首次内容一起生效。默认只生成草稿，后续入队和发布走同一发布合同。
6. **恢复和同步。** 总任务显示各目标成功、失败、跳过及可重试状态。成功项不再执行。跨集合共享内容或链接有依赖时先解析目标，依赖新写入的目标必须组合提交，引用无法解析时阻止确认，不能留下悬空引用。失败回收无引用暂存文件，保留审计与重试需要的产物，按到期策略清理。

[ImportSourceMapping](../../../../../backend/api/lib/groupher_server/cms/import/model/import_source_mapping.ex) 在 M2 已区分目标集合。M3 还要区分来源集合、导航与正文。重连、换目标或解除映射不删除文章。只有路径而无法证实同一性时，由用户确认改名或重新映射。

**导出回环。** 支持选单个或多个集合，明确导出公开版或授权草稿版。导出稳定来源键、导航、正文、附件、内部链接和显式镜像关系，剔除凭据、私有审计和内部主键。导回空社区验证结构、顺序、内容语义、资源和共享关系。同一来源按原映射再次导入同一目标验证零重复创建。只导出部分集合时列明外部依赖和不可携带内容。

## 四种身份和三类映射

| 对象       | 身份规则                                                                                                                            |
| ---------- | ----------------------------------------------------------------------------------------------------------------------------------- |
| 长期来源   | 连接或用户明确选定的来源记录。一次性 ZIP 可选已有来源或建立新记录，不能按文件名猜测。仓库更名可保留已验证来源，删除后重连须确认映射 |
| Dataset    | 按规范化输入、文件及资源摘要、解析器与 schema 版本识别本次产物。ZIP 改名不影响内容身份，解析器升级重新预览                          |
| ImportPlan | 固定 Dataset、操作者、目标集合、落点、基线和逐项决定。目标或决定改变生成新计划                                                      |
| Apply 命令 | 按计划和执行单元使用稳定 commandId，响应丢失恢复原结果，不以当前目标状态推断是否已成功                                              |

来源集合映射到目标 Collection，来源导航对象映射到 TreeNode，来源内容映射到 Article。三个维度分别存稳定键和上次成功状态。不同社区或目标集合分别建映射。源文件改名依靠稳定内容身份，导航移动不复制正文。共享同一 Article 的多个更新先按文章合并，内容冲突时禁止相互覆盖。

### 从清单到落库的唯一性

sourceKey 由服务端绑定可信来源记录。sourceCollectionKey、contentKey 在来源内稳定，nodeKey 在来源集合内稳定。文件路径、标题、slug 和本地数据库主键均不能充当长期来源键。以下为逻辑唯一键，执行单元 ID 限于当前 Job 和计划版本。

| 位置              | 唯一范围与用途                                                                                                                                                                                 |
| ----------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Dataset 与导出    | 导航用 (sourceKey, sourceCollectionKey, nodeKey)，正文用 (sourceKey, contentKey)。同名 intro 合并到同一目标仍保留各自的来源集合键和独立内容键                                                  |
| 目标              | (jobId, targetKey) 绑定已有集合 ID 或新建规格，二选一。多源写同一集合先归并目标                                                                                                                |
| 计划、Item 与暂存 | 前缀 (jobId, planRevision, unitId)。目标操作追加 (targetKey, sourceKey, sourceCollectionKey, nodeKey, operationKind)，共享正文追加 (sourceKey, contentKey)。重试核对摘要，attempt 只控制写资格 |
| 集合映射          | (communityId, sourceKey, sourceCollectionKey, collectionId)，同时校验连接归属                                                                                                                  |
| 导航映射          | (集合映射 ID, nodeKey) 指向 TreeNode，保留节点类型                                                                                                                                             |
| 正文映射          | (communityId, collectionId, sourceKey, contentKey) 指向 Article。各目标分别保留映射和同步基线                                                                                                  |

只有明确共享才复用同一写入。独立导入同一来源到另一集合不自动合并。若同批选择独立副本，为其分配独立内容身份，保留来源追踪。共享正文在同一单元只转换、暂存和写入一次，各目标分别写导航与映射。多个来源指向同一 Article 先按文章合并决定，正文不同必须预览解决。

## 三方比较

Base 是上次成功同步的内容，Source 是本次来源，Local 是当前本地内容。对正文和导航分别比较，D 不存在时按当前可编辑基线解析，不能把已发布且清理 D 误判成本地删除。

| Source 相对 Base   | Local 相对 Base | 预览决定                             |
| ------------------ | --------------- | ------------------------------------ |
| 未变               | 未变            | 跳过                                 |
| 已变               | 未变            | 更新草稿候选                         |
| 未变               | 已变            | 保留本地，不把本地修改错误标为已同步 |
| 双方变化且结果一致 | 同源端          | 只推进同步基线                       |
| 双方变化且结果不同 | 与源端不同      | 显示冲突，等待明确选择               |
| 来源删除           | 本地存在        | 默认保留，展示撤下候选               |

无可靠 Base、身份不明或本地对象已删除时要求明确映射或处置。只在目标成功提交后推进对应基线。共享文章即使只有来源变化，也须先展示影响范围并由有正文权限者确认。应用时核对 D 的存在性、ID、revision 及公开版本，禁止批量自动覆盖其他人的共享草稿。

### 基线与保留本地

每条映射独立保存 SyncBaseline，记录 sourceRevision、sourceDigest、localDigest、normalizedContentDigest、contentVersionRef、navigationDigest、codecVersion 和资源摘要。保留可还原的不可变 Base，活跃映射引用的基线不得随预览清理。共享 D 更新后，其余映射按各自 Base 判断本地变化。

source-md-v1 与 doc-sync-v1 的摘要不可直接比较。原始摘要只用于同侧检测。将 Base、Source、Local 转成相同版本的规范富文本，去掉临时 ID，保留语义顺序和样式，图片按资源摘要、内部链接按稳定引用比较。导航单独比较。解析器或算法升级时重算三方，无法恢复 Base 则人工确认。

A 同步后，用户对 B 选择保留本地，单独记录来源身份和摘要、本地摘要、A 基线引用、映射实例、算法版本及共享受众。仅在上述条件完全相同且权限仍有效时再次遇到 B 才免重复提示。任一变化重新评审，C 仍对 A 比较。该决定不推进同步基线，也不授权未来覆盖。

公开计划的操作仅在正文或导航保留本地时提供 `retained`，其中只包含 `contentDecision` 和 `navigationDecision`。没有保留决定时省略整个字段。基线引用、映射事实和受众摘要只用于服务端复核。

## 容量与失败边界

D0 采样后在 M2 明确发布候选上限，M3 压测前记录试验规模，切换前确定单计划页面数、节点数、最大深度、正文与附件总量、内部链接数及事务时长预算。预览和执行都检查上限，超限返回具体维度及拆分建议。拆分成可独立确认的新计划，不能暗中把一次原子应用拆成部分提交。验证边界值、超限、同包不同社区、同来源不同集合、解析器升级、断线重试和预览后目标变化。
