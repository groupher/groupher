# Observer 与 Passport 并行执行计划

> 2026-12-14。本文记录首版各批次的实施依赖。当前实现、实际数据库版本、SQL 对照和验收证据见[实施基线](observer-passport-baseline.md)，领域合同见[主设计](observer-passport.md)，工具验收见 [MCP Insights](../mcp/roadmap/insights.md)。

建议 **A 批并行取证，统一基线后分两条线实施，数据库变更按批次依次验收**。第一条线做权限和诊断，第二条线做数据库前缀和凭据。首个可用成果是社区管理员从 Finding 追到一次真实异常；随后平台管理员可以从 MCP Finding 追到 Trace。

## 1. A 批可以立即开始的清点

以同一份提交和工作区差异为输入。开始时记录 `git status -sb`、两个 HEAD、merge-base、未跟踪文件、工作区补丁及数据库迁移版本。当前参考为 dev 的 `46a15b47c`、MCP 专项的 `39e7c00b2`，共同基线 `18d7fe10a`。以执行时快照为准。

| 任务        | 并行范围                                                                 | 交付与完成条件                                                                                                                                                                                  |
| ----------- | ------------------------------------------------------------------------ | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| A1 · 整合   | 比较两侧提交、工作区和未跟踪文件                                         | 按文件列出保留内容、语义冲突、处理顺序和整合目标。重点核对 cms.ex、Passport、Review、API token 测试、命名 lint 和 docs/mcp。保留新 Scope 命名、专项凭据逻辑与已有验收记录。                     |
| A2 · 权限   | 清点各 Context、GraphQL、Gate、任务、seed 和测试的 Passport 调用         | 每个入口列出调用方、Scope 来源、事实所有者、锁与事务、目标 Facade 和回归测试。标出直接访问 Store 及可能反向依赖的路径。                                                                         |
| A3 · 数据库 | 比对两侧 migration、Ecto、DBPrefix、原生 SQL 与可读的 PostgreSQL Catalog | 逐对象列出现名、目标名、引用方、索引、外键、约束、视图、函数、触发器、序列、数据库权限与迁移批次。覆盖脚本、部署和应用外消费者，特别核对硬编码 account 和 MCP quota。缺少专项库时标记证据缺口。 |
| A4 · 事务   | 跟踪 Command、Ticket、Credential 管理和访问事件                          | 每条路径列出开事务者、事实产生点、写入失败后果、重试键、恢复依据和读取方。覆盖回执 unknown、投影 rebuilt、拒绝早于身份识别的路径。                                                              |
| A5 · 测量   | 与 A2、A4 同时准备固定夹具，独占测试库时采样                             | 按下节记录权限、写入、日志查询的实际 SQL 和耗时。整合前只标注来源版本，整合后补齐或复测受影响项。                                                                                               |
| A6 · 汇总   | A1–A5 返回后由一个负责人汇总                                             | 生成 `docs/migrations/observer-passport-baseline.md`，记录证据、缺口、整合目标和各批预期结构。每个待改对象都有唯一负责批次。                                                                    |

同一人执行时可并发运行独立的只读查询。多人执行时建议三组，分别负责 A1+A2、A3、A4+A5，A6 集中写文档。MCP Phase 0 的 SDK 参数拒绝、请求关联和 Agent 反馈实验可单独准备，实际客户端验证按运行环境排期。

### A5 的测量口径

- Global、Community、Article 分别覆盖授权与拒绝。对比社区统计自行取 Scope 与传入 Scope、文章编辑联合查询与单次请求多 action 复用。已有 3 条与 1 条 SQL 的结果仅作社区统计参考。
- 采集 Credential Grant 与 MCP 分析查询，区分字段检查与业务查询。对照 Command 首次执行、重放和待确认，Ticket 成功、回滚与重试，以及日志列表、统计、详情和按用户过滤。
- 每行记录提交及补丁、入口、夹具规模、实际 SQL 来源与次数、数据库耗时、端到端耗时、采样次数、返回结果、测试路径。前台请求和异步 Job 分别计量。未实测项写明原因与负责补测的批次。

## 2. 统一基线与依赖

A1–A4 可直接读取两个版本。先确认整合后的目标提交包含五工具、Credential/Grant、共享额度和命名检查，解决重叠文件后复核编译、权限与 MCP 测试。正式拆分以相同整合基线为起点。未合入的专项路径不能按 dev 已实现计入验收。

| 执行窗口 | 权限与诊断线                                           | 前缀与凭据线                                          | 交接点                                                                                                     |
| -------- | ------------------------------------------------------ | ----------------------------------------------------- | ---------------------------------------------------------------------------------------------------------- |
| ①        | B1 提取 Passport，维护 Scope、Gate 调用及权限测试      | B3 调整 Analysis 贡献表与 CMS 发布限流                | 两者可并行实现。统一协调 DBPrefix 和迁移序号，各自对照 A5 验证。                                           |
| ②        | C1 建立 Observer，接管诊断持久化、查询、清理与读取审计 | B2 调整 Accounts 前缀和 MCP 额度                      | C1 依赖稳定的 Passport 接口。B2 与 B1 共用账户模型时错开写入。两侧只通过约定的 Facade 交接。               |
| ③        | D1 实现共享 Findings、Command 和 Ticket Detector       | C2 在 B2、C1 完成后切换凭据字段及访问审计             | D1 依赖 C1 的事件与输入合同。C2 和 D1 分别维护 credential_access 与 findings，集成负责人合并 observer.ex。 |
| ④        | D2 社区 Findings → Events                              | E1 托管调用采集、Traces 及平台读取权限                | D2 依赖 D1。E1 依赖 C2 的身份合同。共享组件、菜单、权限声明和生成物先固定接口与写入人。                    |
| ⑤        | D2 验证社区隔离、筛选与证据                            | E2 在 D1、E1 后接入 MCP Detector 和 Findings → Traces | 用真实页面复核全局与社区权限。反馈工具、AI 归纳和产品关联后置。                                            |

表中窗口是推荐排期。B3 独立于 Observer，可在其他窗口完成。B2 与 C1 可互换先后，C2 必须等两者都完成。只有一套可写运行环境时，建议按 B1、B3、B2、C1、C2、D1、D2、E1、E2 依次集成。每步使用上一步已通过的结构。

## 3. 独立验收与中间数据库状态

| 对象     | 专项基线                          | B2 完成                            | C2 完成                               |
| -------- | --------------------------------- | ---------------------------------- | ------------------------------------- |
| 凭据     | account.credentials               | accounts.credentials，type/source  | accounts.credentials，mode/type       |
| 授权     | account.credential_grants         | accounts.credential_grants         | accounts.credential_grants            |
| 管理审计 | account.credential_audit_events   | accounts.credential_audit_events   | accounts.credential_management_audits |
| 访问事件 | account.credential_request_events | accounts.credential_request_events | observer.credential_access_events     |
| MCP 额度 | account.mcp_quota_buckets         | accounts.mcp_quota_buckets         | accounts.mcp_quota_buckets            |

- **B1** 交付独立 Passport 与 passport.global_passports，保留 CMS 成员关系。验证 Scope 一致性、受限凭据上限、撤权、并发修改和联合查询次数。
- **B3** 交付 analysis.community_contributes、analysis.user_contributes、cms.publish_throttles。验证贡献统计和发布限流。
- **B2** 只切换账户命名空间，验证旧字段语义下的 API、MCP、OAuth 和跨节点额度。**C2** 再验证新字段及审计归属，覆盖 Owner 失去 Lord、非 Owner 全部或部分管理、空 Grant、OAuth 独立授权和无效凭据。
- **C1** 交付 observer.diagnostic_events、ticket_projection_inputs、diagnostic_read_audits。故障注入验证 Command 尽力记录、Ticket 确认事务失败回滚及回滚后独立记录。验证用户和 Ticket 同行匹配、读取审计、游标与清理。
- **D1** 验证重复计算、零命中、旧任务晚到、查询失败、回执两段过期和投影恢复。**D2** 验证社区权限在标题、指标、筛选和证据上的一致性。
- **E1/E2** 按 [MCP 首版验收](../mcp/roadmap/insights.md#phase-1--内部首版)执行 100 条固定样本。验证采集关闭、未确认身份、下钻一致、仅全局读取者和仅社区管理员。

## 4. 协作与发布

1. 集成负责人统一维护 Context Registry、DBPrefix、顶层 Facade、共享 GraphQL 合同与生成物、Dash 菜单、迁移序号和汇总文档。任务先约定需要的公开函数与数据形状，共享文件由一个写入人处理。碰到新的交叉依赖时暂停相关写入，其他独立任务继续。
2. 采用当前工作区。分工表仅描述可并行边界。使用子代理、新建或切换 worktree、切换共享 Dev Hub 都遵守仓库授权约定。共享工作区中的测试可能包含另一批未完成代码，记录实际补丁，集成后按影响范围复核。
3. 并发数据库测试使用独立且可丢弃的数据库。共享同一库、构建目录或 Dev Hub 时串行运行冲突步骤。迁移按集成顺序分配版本，通过空库重放、上批结构升级及目标对象核对。历史迁移保留原语义。按[数据库演练流程](../../.agents/skills/db-migration-rehearsal/SKILL.md)验证恢复。
4. 每批交接写清输入版本、改动文件及对象、验证命令、实际结果与耗时、待验项和下一批可用接口。失败时保留证据，修复后复测受影响入口。验收依据见[验证指南](../infra/tooling/validation.md)。

## G 批 · 独立复审整改

[本地整改与验收](evidence/observer-passport/g-review.md) · [独立复审提示词](evidence/observer-passport/g-review-prompt.md)

| 工作               | 审查项       | 验收条件                                                                                                         |
| ------------------ | ------------ | ---------------------------------------------------------------------------------------------------------------- |
| Finding 处置与复查 | P1-01、P2-01 | 处置时冻结原证据，补充历史与新版复发分别查询，人工重开使用复发快照。在 1、10、50 个关闭组上核对 Calls 查询规模。 |
| Worker 响应分类    | P1-02        | 响应头后的超时、读流错误和无效响应归为未知，可信 GraphQL 错误归为执行失败。用托管 HTTP 工具调用验证。            |
| 反馈率             | P2-02        | 固定窗口、工具、类别及入库截止点。分页翻页时分子和分母保持一致；没有可反馈调用时展示暂无样本。                   |
| 工具统计合同       | P2-03        | 工具准入从 Manifest 生成，校验产物一致性。工具专属诊断字段维持显式白名单。                                       |
| 社区成员锁         | P3-01        | 由 CMS 验证并锁定 Lord 成员身份，Accounts 保持凭据、Grant 和审计事务。覆盖多社区锁顺序与权限交接。               |
| 社区证据留存       | P3-02        | 长期或重新命中的 Finding 按当前快照证据判断过期。覆盖部分过期与新证据仍完整两种情况。                            |

完成定向回归后，核对 GraphQL 生成物、Context 与 Facade 检查，验证当前 Dev Hub 的受影响产品入口，并在干净数据库跑最终后端回归。保留独立审查的复现条件和本轮结果，交回原线程复审。

## H 批 · 证据一致性与工具结果校验

- H1 与 H2 共用 Observer 返回的快照标识和有效证据范围。复现两次请求之间的检测写回，核对自动刷新、分页重置、补充历史和重开后的混合版本下钻。
- H3 在各工具的 Manifest 上声明结果校验规则，验证错误根字段、空值和错误结构对结果、上游状态与反馈资格的影响。
- H4 通过独立数据库、托管 HTTP 工具入口、Dev Hub 浏览器和后端全量回归验收。[实施证据](evidence/observer-passport/h-review.md)
