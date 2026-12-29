# Icons 复审与实施任务

> 状态：planned

[长期架构与验收](target.md) · [专题入口](../README.md)

以下两段可分别交给独立复审 Agent 和实施 Agent。设计决策以 target.md 为准。若任务来自未合并的本地文档，请提供来源仓库根目录，包含 docs/icon 和 .agents/skills/icons。复审和实施使用同一份设计输入。

## 独立复审 Prompt

```text
请对 Groupher Icons 长期方案做独立、只读 Review。先读仓库 AGENTS.md、docs/icon/README.md、docs/icon/roadmap 下的 target.md、architecture.md、implementation.md、authoring.md 和 .agents/skills/icons/SKILL.md 及 references/lifecycle.md，检查 PR #637 的实际合并状态、基准 SHA、候选 SHA、工作区及未提交差异。若目标文档只在指定来源目录，直接读取该目录。禁止修改、切换工作区、提交、部署或合并。

第一轮审设计，后续按交付的准确 SHA 审实现。以实际入口和产物为证据，重点走读以下反例。
1. 业务写 Icon.Close、Logo.Codex 后，是否在 Vite 扫描前拆分？检查 Core 跨包、同名变量遮蔽、动态访问逃逸、Lint 与现有扫描器冲突、SSR、HMR、测试以及 Gallery 复制代码。
2. 从一个 SVG 追踪到 React、Widget、Inspire Me、Gallery 和公网资源。检查许可、重复 ID、安全、React 隔离、未用图形、首屏体积及独立请求。区分专用图形和漏迁移。
3. 分别模拟新增品牌、更新自选图标、只改 Gallery、更新内联图标。检查站点根路径、宿主同源代理、存量 Marker、清单加载时机、Sprite 哈希、缓存、并发发布、断网、旧标签页和回滚。
4. 核对 Skill、文档和全部 build/deploy 触发与实际行为。核查原始证据、CI、评论和失败样本，不把历史结果当本次通过。

按严重度报告可复现问题，附文件行号、触发、影响、最小修复及验证方式。分列新问题、已闭环、外部阻塞、未测。对准确候选回复 CHANGES_REQUESTED 或 REVIEW_PASSED。仅设计复审请明确写“设计”，不批准上线或合并。若已明确授权跨线程回传，将结论发回指定实施线程。
```

## 实施 Prompt

```text
请完整实施 Groupher Icons 长期架构。目标文档为 docs/icon/roadmap/target.md，独立复审要求见同目录 handoff.md。先核对当前授权、仓库 AGENTS.md、GrStack、fe、module-docs、项目 icons Skill 和验证指南。

先查 PR #637 是否已合入 dev。以包含独立包、Gallery 和宿主发布修复的最新集成基线实施，记录 SHA。若尚未合并，先对实际候选与目标做差异审查，完成不依赖合并的准备，禁止擅自合并或在旧 dev 重做首轮迁移。使用已授权的目标工作区。若来源工作区的更新尚未提交，逐文件对照 docs/README.md、docs/icon/README.md、docs/icon/roadmap/{README,architecture,implementation,authoring,target,handoff}.md、.agents/skills/icons/{SKILL.md,references/lifecycle.md}。合并相关改动，确认 .gitignore 允许项目 Skill。保留目标分支的 baseline.md、现行说明、已验证接口和无关工作，不整目录覆盖。同步更新目标分支 frontend/icons/README.md、app/README.md 及素材指南。

先做独立设计复审和现状盘点，按依赖连续推进到完整交付。不要停在方案、基线、试点或单个阶段。独立检查可并行，共享清单、生成文件和发布配置统一协调写入。
1. 冻结实际单文件入口基线。统一 providers、原生 SVG、清单和确定性生成，保持语义复用、状态覆盖、授权来源、写锁、失败恢复和报告失效。删除重复事实源。
2. 实现基于绑定分析的构建前按需转换和可执行 Lint，接入本地、CI、引用扫描与类型测试。先证明 dev、依赖扫描、HMR、SSR、client、预渲染、测试均按需，再批量迁移业务为 Icon.* 和 Logo.*。同步修正 Gallery 复制、示例与项目 icons Skill，禁止把全量命名空间留给运行时。
3. 迁移 Inspire Me 和 Lit Widget，验证标准 SVG 子路径、样式、许可、Shadow DOM 和 loader 隔离。Widget 不引入 React。盘点其余消费者和专用 SVG 例外。
4. 实现 Gallery 与静态资源独立发布、无人工版本号的根路径、宿主同源代理、Devicon 自托管、按需目录和缓存更新。先保证新资源可用，再切换消费者。演练失败、并发、回滚和权限边界，最后清理重复同步与错误触发。不得改变已保存 Marker 的含义。
5. 执行 target.md 全部验收。按仓库工作流运行文档、格式、类型、图标检查、单测、各宿主生产构建、真实浏览器和严格对照。通过 Dev Hub 使用 /home/xx 或隔离夹具，禁止写生产数据。报告保存在 .playwright/，记录准确 SHA、命令、样本、失败和未测原因。
6. 更新文档、Skill、CI、发布与回滚指南。按已获授权提交 PR、监控 CI 和评论、在隔离环境及允许的公网范围验收。将候选 SHA、完整证据目录和只读复审 Prompt 发至已授权的独立复审线程。逐项修复并复测，更新 SHA 后再次复审，直到无新增阻塞。禁止用降级检查、跳过断言或历史结果替代通过。

如缺少外部权限或隔离环境，继续能做的工作，最后列清具体阻塞和所需授权。不得擅自切换共享运行时、修改生产 DNS 或部署生产。完成后报告变更、证据、未测、PR、最新 CI 与评论状态，等待用户合并。
```
