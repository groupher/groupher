---
name: cms-assets
description: 审计、设计、实现或排查 Groupher CMS 的资产标识、上传与确认、Article WorkingCopy 和 Snapshot 的资产引用、使用情况投影、删除保护、替换、存储服务清理，以及与 Assets Hub 的交互。普通图片样式和 CMS 资产以外的通用文件上传不适用。
---

# CMS 资产

Phoenix 管理业务事实，Assets Hub 执行存储对象操作。修改某个内容版本持有的资产引用时，与修改资产记录本身分开处理。

## 当前契约

- 从 [Assets Hub 指南](../../../docs/assets-hub/README.md)了解职责、实际调用方和测试。版本归属遵循 [Article 契约](../../../docs/feature/article/working-copy-snapshot-target.md)。
- 修改 Phoenix 时检查[公开接口与工作流边界](../../../docs/migrations/cms-assets-refactor.md)。处理存储服务时查阅[本地运行指南](../../../docs/assets-hub/local-runtime.md)。

## 职责归属

```text
用户修改资产记录 -> 具体的 CMS Command -> Gate -> Receipt -> Assets.Persist
上传、存储服务操作或替换 -> 具名的持久化 Workflow -> Effects/Outbox -> Assets Hub
保存 Article 内容 -> Article 事务 -> Assets.Refs -> 由版本持有的 ArticleAssetRef
读取资产或使用情况 -> Assets.Query -> 类型化投影
```

- `CommunityAsset` 管理社区范围内稳定的业务标识和元数据。Assets Hub 负责在存储服务上执行对象操作。
- 每条 `ArticleAssetRef` 只属于对应资源的一个可变 WorkingCopy 或一个不可变 Snapshot。它不构成第二条资产记录，也不嵌入 `ArtimentBody`。
- 发布时将正文、封面和资产引用一并冻结到 Snapshot。历史 Snapshot 保持不可变。
- 判断是否允许删除，要查能阻止删除的权威引用，并确认引用数据是否完整。用于界面展示的使用次数不能作为删除依据。
- 存储服务上的删除、清理和对账由持久化副作用或工作流执行，不放入用户 Command 的同步步骤。
- Assets Hub 不查询 Phoenix 数据表，Phoenix 不将特定存储服务的签名 URL 持久化为内容标识。

## 工作步骤

1. 修改前先区分是针对资产记录的 Command、上传或确认的 Workflow、内容持有的引用变更、读取投影，还是存储服务上的副作用。
2. 从外部调用方使用的公开 `GroupherServer.CMS` Context 开始，沿内部 `CMS.Assets` 能力追踪标识与事务归属，核对 schema 约束、GraphQL 或服务接口、测试和现行文档。
3. 修改引用时，一起验证 WorkingCopy 与 Snapshot 的归属、复制与冻结行为、完整性检查、删除保护和级联清理。
4. 涉及存储服务时，核对幂等标识、持久化重试与恢复、能力授权范围和对账。不要把直接修改存储对象的操作加入用户事务。
5. 运行有针对性的 Assets、Article 和相关服务测试，以及编译、类型检查、文档检查和 `git diff --check`。
