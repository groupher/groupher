# 图标重构的迁移前基线

> 状态：current

本轮以 `7c76880da19555d0a572605e74f69a6b4990c9c2` 为基准。迁移前快照包含主工作区中
已重新归类的品牌文件、已有 SVG ID 修复、相关消费者和未跟踪素材。Dashboard integrations
的混合修改只继承 Email 引用。凭据和 MCP 修改保留在主工作区。

## 留存与复现

原始快照、构建文件、浏览器记录和报告保存在本轮 worktree 的
`.playwright/icons-refactor/baseline/`。用构建阶段归档的源码和构建物复测，
`snapshotId` 用于核对报告是否看的是同一份源码，`comparisonHash` 用于核对两个版本
是否在同一环境与路由条件下测量。

- 初次独立引用扫描使用 `3d74c5189d1b2f62958cd975f64abab1b77bb56959359e969b74a86d2f27df16`。
- 用生产构建时的 Widget 配置补齐归档后，按快照指纹重算引用报告。构建基线和对齐的
  引用报告使用 `3275d7584effc8012a82e1e9144df37495d6219a1c4bf122cc1706071dcdf407`。
  初次引用报告和逐文件对齐记录同时保留。
- 迁移前 Dash、Community、Apply、Landing 与 Widget 均完成生产构建。Landing 和
  Widget 的静态浏览器记录可通过正式构建文件重放。Dash 的原实现另通过主 worktree
  托管环境保存了已登录的工作台截图。SSR 宿主及交互的证据覆盖范围由 Bundle 报告标注。

对齐后的报告包含 4,387 项原始素材、1,796 条引用和 637 条有样式风险的调用。IconHub
当前构建用到的锁定依赖扩大了历史已跟踪的素材目录。迁移前后 Dash 实际发布的 4,495 个
单文件 SVG 和 4 个 Sprite 文件逐字节一致。
