# M3.0 身份与依赖分组离线用例

> 状态：current

在 worktree 根目录运行以下命令。仅使用 Node 内置测试和断言。每个 test 内同时给出输入和手写预期，按测试名定位。

```sh
node --test docs/import/m3-0/c/cases.test.mjs
```

本轮 Node v24.12.0，15 项通过，失败、取消、跳过、待办均为 0。测试检查样例中的键、图和状态变化。数组及字母是本地测试坐标，A、B、C、L 表示同一规范化版本下的内容等价类。图中 D、C、S、E 分别代表 Desktop、Cloud、SDK、Extra，版本场景中 D 表示工作副本。

## 来源与预期

- [多集合合同](../../../feature/docs/roadmap/architecture/import-contract.md)「四种身份和三类映射」「从清单到落库的唯一性」。相同发起命令重试复用 Job，变更操作者、社区、来源或命令分别隔离。目标必须二选一。同名 intro 保留独立正文，显式共享的 setup 在一个单元内转换、暂存、写入各一次，两个目标分别保存导航、映射和基线。独立副本另分配内容身份。两来源写同一 Article 时异文须先解决。
- [架构方案](../../roadmap/import-architecture-refactor.md)「一个任务如何处理多个集合」和 [ImportPlan](../../import-plan.md) 第 5、8 节。归并目标后，硬边按无向连通分量分组。D 与 C 共享写入，guide 也映射到 C 并引用 E 的新节点，故 C、D、E 同组。S 只引用 D 的可独立校验对象，单独提交。S 已成功后跳过 cloud，保留 desktop、guide、extra，剩余分为 D 和 C、E 两组，须换版重新确认。缺失引用阻止确认，软引用提交时失效则受影响单元零写入。
- [验收剧本](../../roadmap/import-export-acceptance.md)「故障与并发」「导出回环」。单独场次中 S 先成功，D 和新建 C 在写 C 的树时失败，暂存的事务内变更全部丢弃。原样重试后仅一份共享草稿和两份目标映射。响应丢失恢复原回执，读取前复核权限。同包同目标再导零新增。暂存同项同摘要重送计数仍为 1，异摘要拒绝，旧尝试无写资格。
- [多集合合同](../../../feature/docs/roadmap/architecture/import-contract.md)「三方比较」「基线与保留本地」和[交互设计](../../roadmap/import-export-ux.md)「审核差异」。正文与导航分别比较。保留本地后基线仍为 A，完全相同且仍有权才免提示，C 仍对 A 比较。共享更新后其他映射按各自基线比较。仅目录移动时正文跳过。
- [架构方案](../../roadmap/import-architecture-refactor.md)「版本和范围」。导入 V4 后 P、Q、D 依次为 V1、V2、V4。测试选择旧 Q 发布成功分支，发布后 P 为 V2，D 仍为 V4。无法保留 D 时必须明确冲突。仅当操作消费队列状态时才依赖 Q。

## 交接与边界

A 组负责 v2 包校验。其 B 包中的独立 intro、共享正文和跨集合链接可用于复核本组身份与图预期。C 组从已解析事实起步。真实仓库人工预期由 B 组提供。M3.1 至 M3.3 可将这里的输入和预期分别接入 Job、计划与事务测试。

Phoenix 依照架构方案「职责与时序」第 4 步生成权威 Plan，确认和执行以该 Job 的 planRevision 为准。Node 按 ImportPlan 第 6 节保存同一份不可变 Plan 作为 Preview artifact，供审核读取。改选由 Phoenix 生成新版本。

本轮只验证离线样例。未覆盖包解析、真实摘要与富文本规范化、权限查询、调度、并发锁、数据库事务、实际发布、容量边界及跨端错误码一致性。回滚与发布用内存状态表示，真实故障注入留给后续验收。
