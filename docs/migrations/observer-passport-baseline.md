# Observer 与 Passport 实施基线

记录日期 2026-12-14。批次及中间数据库状态见[执行计划](observer-passport-execution.md)，目标合同见[主设计](observer-passport.md)。

[源文件调用点与 Catalog 清单](evidence/observer-passport/entry-inventory.md)保留了两侧基线的定位信息。

## A1 · 整合

| 输入                | 本次实际版本                                                |
| ------------------- | ----------------------------------------------------------- |
| 当前 checkout `dev` | `46a15b47c`，包含未提交的 Scope、Review、命名检查和设计文档 |
| 本地远端跟踪引用    | `origin/dev` 为 `1831354c6`，已包含命名 lint PR             |
| MCP 专项            | `dude/mcp-sdk-phase1` 为 `39e7c00b2`，包含 `1831354c6`      |
| 共同基线            | `dev` 与 MCP 为 `18d7fe10a`                                 |

需以 MCP 专项的完整托管、五工具、Credential/Grant、额度和验收记录为输入，叠加当前 `dev` 的 Scope 改名。两个分支的提交可以合并。把当前已跟踪工作区内容加入模拟后，Git 报出以下四个冲突。当前 `dev` 的 staged、unstaged、untracked 和 MCP 专项的本地补丁已取快照，临时证据目录为 `/tmp/groupher-observer-audit.UdgFvL`。

| 文件                                                                                   | 整合处理                                                                                                                             |
| -------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------ |
| `cms.ex`、`cms/passport.ex`、`cms/articles/trash.ex`、`cms/review/commands/recheck.ex` | Git 可合并。逐条核对 Credential actor 与 Scope 改名均生效，Review 保留已改名入口。                                                   |
| `api_tokens_test.exs`                                                                  | 专项已删除旧测试。当前两行变动均为 Scope 改名，覆盖的授权、超范围和撤权行为交给专项 `credentials_test.exs`，同步其中旧 Scope 调用。  |
| `scripts/check-cms-facade-boundary.mjs` 及测试                                         | 保留远端全 CMS 递归扫描。Passport 和 CMS 根门面检查 `get_`、`load_`，Passport 额外覆盖私有定义及提取后目录。                         |
| `community-api-tokens.md`                                                              | 保留 API 原迁移与验收，合并现行 Credential、手动 MCP、托管 OAuth 与共享 Passport 的说明。                                            |
| `docs/mcp/`                                                                            | 当前有六个与专项同路径的未跟踪文件。保留本地 Insights、交接和目录定位，逐文件核对专项链接与验收记录。                                |
| 专项 Credential 界面本地补丁                                                           | 两份 i18n、表单、secret、入口、测试和未跟踪 `McpCredentialCard.tsx`。保留原 checkout 的补丁，C2 切换字段时核对与当前表单的语义差异。 |

## A2 · Passport 入口和事实

| 入口                                            | 当前 Scope 和事实                                                                                                                     | 锁与目标                                                                                                | 回归入口                                                                                                                                                    |
| ----------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------- |
| GraphQL `Middleware.Passport` 与 API 字段检查   | actor 由请求上下文提供。资源定位、Global/Community facts、action 元数据和 thread 依赖共同参与。受限 Credential 再叠加目标社区 Grant。 | 预检走 Passport 纯授权，资源最终 Gate 留在 CMS。入口解析留在 Web 或 CMS。                               | `middleware/passport_test.exs`、`passport_action_contract_test.exs`、专项 `credentials_test.exs`                                                            |
| CMS Gate 读 scope 与写 access                   | Community/Article 由 Gate 加载。联合读取取 Global、社区管理员、文章作者与共同编辑，再按 actor 和 resource 绑定。                      | CMS 保留资源锁、生命周期和联合事实查询，Passport 持有 Scope 构造与授权判定。                            | `loaded_scope_test.exs`、`cms/gate/`                                                                                                                        |
| Gate Article/Comment 列表                       | 两个 scope 模块直接调用 `Passport.Store.action_predicate`，按全局、社区或绑定生成 SQL 条件。                                          | CMS 接管资源查询组合，通过 Passport Facade 取得 action 及权限含义。                                     | `cms/gate/scope/`                                                                                                                                           |
| CMS 日志查询                                    | LoggerScope 传当前 Community Scope。Workflow 两处直接调用 Store，分别检查 `logger.read` 和 `logger.user.read`。                       | B1 改用 Passport 公开入口，C1 将查询与读取审计迁入 Observer。                                           | `community_logger_test.exs`、`logs_test.exs`                                                                                                                |
| CMS 统计、资产、回收站、历史、Review 与文档队列 | 预加载 Scope 或按现有资源取得事实。Review 同时消费 Global 与多个 Community Scope。                                                    | 已加载事实保持复用。CMS 持有关系及相应 Gate，Passport 提供绑定 Scope 和 action 判定。                   | `global_facts_graphql_test.exs`、`community_facts_graphql_test.exs`、`trash_read_review_test.exs`、`doc_passport_scope_test.exs`、`query/analysis_test.exs` |
| 权限管理、Seed、维护和测试                      | Global、Community、Article 三类版本记录。Production Seed 并发测试、Global/Community 及评论准入测试有 Store 直连。                     | Global 写入及版本判断归 Passport。CMS 成员命令仍按原事务锁定、校验归属与 revision。Seed 走对应 Facade。 | `global_concurrency_test.exs`、`community_admin_concurrency_test.exs`、`article_co_author_concurrency_test.exs`、`production_seed/*_concurrency_test.exs`   |

`Catalog` 依赖 CMS.GateAction 的 action 元数据和 thread 目录。B1 需先明确这组注册数据的归属，再移动 Passport。仅移动命名空间会保留 Passport 对 CMS 资源和查询的依赖。范围调用的源码索引由临时快照保留，后端 Elixir 文件由源码检索和测试核对，当前 CodeGraph 索引未覆盖 Elixir。

## A3 · PostgreSQL 和消费者

本地使用一次性库 `groupher_observer_audit_UdgFvL` 空库重放至 `20261208000003`。克隆成 `groupher_observer_mcp_UdgFvL` 后重放专项新增的 8 条迁移，约 1.98 秒，终点 `20261212020000`，共 857 条。以下依据副本 PostgreSQL Catalog。

| 现状与结构                                                                                                                              | 目标与批次                                                                                          | 消费者与切换检查                                                                                                                                                      |
| --------------------------------------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `cms.global_passports`，2 索引、revision check、用户 FK RESTRICT                                                                        | `passport.global_passports`，B1                                                                     | Global Scope、Seed、Gate 联合查询及跨域 FK。成员及共同编辑关系仍在 CMS。                                                                                              |
| `statistics.community_contributes`、`user_contributes`，各 3 索引，日期唯一索引、各自 FK 和自有序列                                     | `analysis` 同名表，B3                                                                               | Analysis contribution 模型、GraphQL 查询和事件消费。                                                                                                                  |
| `statistics.publish_throttles`，2 索引、用户 FK、自有序列                                                                               | `cms.publish_throttles`，B3                                                                         | CMS Gate 发布频率模型与测试。先移动限流，再处理剩余统计命名空间。                                                                                                     |
| `account` 下 18 表、16 序列、54 索引                                                                                                    | `accounts`，B2                                                                                      | Accounts 模型、OAuth flow 字面值、MCP quota Ecto schema 和测试。核对跨 schema FK、用户删除和 login 防护、Ticket 刷新、Docs 清理、Dev Hub drop 检查及 OAuth 运维 SQL。 |
| `account.credentials`，7 索引、issuer/user FK、用途和来源形状检查；`credential_grants`，3 索引、credential/community FK、权限 JSON 检查 | B2 只换前缀；C2 将凭据改为 `mode/type`，Grant 保持 Accounts                                         | OAuth 来源必须是 MCP，手动凭据形状和 OAuth 授权形状互斥。C2 配套改动 Auth、GraphQL、Dash、seed 和测试。                                                               |
| `account.credential_audit_events`，5 索引、前后权限 JSON 检查；`credential_request_events`，4 索引                                      | B2 只换前缀；C2 分别到 `accounts.credential_management_audits`、`observer.credential_access_events` | 前者读管理事件，后者消费 API/MCP 准入结果。两表当前均无外键，历史访问缺可信类型时按主设计处理。                                                                       |
| `account.mcp_quota_buckets`，复合主键使用 `bucket_type`，另有 `observed_second` 索引                                                    | `accounts.mcp_quota_buckets`，B2                                                                    | MCP Quota 原子 UPSERT、清理 Job、SQL telemetry 测试、跨节点共享行为。                                                                                                 |
| `cms.logger_events`、`logger_inputs`、`logger_read_audits`，分别有 7、5、3 索引                                                         | `observer.diagnostic_events`、`ticket_projection_inputs`、`diagnostic_read_audits`，C1              | 三表的 community FK 及 inputs 对 events 的级联、匹配索引、保留期 Jobs、GraphQL 读审计、票据和回执写入。                                                               |
| `cms.command_receipts` 及 `cms.ticket_interaction_intents`                                                                              | CMS 保留，D1 消费                                                                                   | 回执按身份组合唯一键查询，Ticket 关联按 change/Ticket/input。D1 新建 Findings 及独立 Detector 截止点，E1 新建 MCP 调用。                                              |

Accounts 表为 achievements、browser_sessions、collect_folder_entries、collect_folder_entry_backfill_failures、collect_folders、credential_audit_events、credential_grants、credential_request_events、credentials、followers、followings、geos、mcp_quota_buckets、oauth_flows、oauth_providers、profile_view_dedupe_states、socials、users。副本 `users` 有 83 条入向 FK 和三个业务触发器，由 `prevent_user_login_change` 和 `guard_users_physical_deletion` 两函数维护。两个旧命名空间无视图，且无单独 schema ACL；`cms` 有 `cms_ticket_write` USAGE，C1 必须对照诊断事务实际执行角色复核迁入表权限。副本无法代证生产角色、自有脚本或仓库外消费者。

B3 通过 `CREATE SCHEMA IF NOT EXISTS analysis` 复用 Press 所在命名空间。用 `ALTER TABLE ... SET SCHEMA` 将两张贡献表移入 `analysis`，将 `statistics.publish_throttles` 移入 `cms`。最后用 `DROP SCHEMA statistics RESTRICT` 确认旧命名空间为空，若有其他对象则整条迁移回滚。回退时重建 `statistics`，仅迁回这三张表，保留共享的 `analysis` 与 Press 权限。核对表、索引、序列、外键及 Press 对象身份和授权。

## A4 · 事务与恢复

| 路径                     | 权威事实和失败边界                                                                                                                                            | 关联与恢复                                                                                                                                                                            |
| ------------------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Command Receipt Runner   | 同一事务 claim、业务写入、finalize。成功与重放诊断尽力写，Store 在事务内使用 savepoint。错误或异常退出后另行记录，调用方原错误保留。                          | `initiator_type + initiator_key + command_id` 唯一，unknown 的 operation_ref 可能为空。C1 补全日志内部身份。D1 批量核对回执，区分 24 小时确认与 30 天身份窗口，读取失败保留前次发现。 |
| Ticket Intent 与反馈重建 | `InteractionIntents` 持有事务、资源锁、刷新、诊断及 acknowledge。诊断关联失败回滚。失败诊断和终态 marker 在原事务之后尝试。Rebuild 在成功记录后 acknowledge。 | 事件键保持稳定，Job attempt 区分真实重试；按同一输入同时匹配用户和 Ticket，按后续 published/rebuilt 判定恢复。                                                                        |
| Credential 管理          | Accounts 负责签发、授权、轮换、撤销和锁定写入，成功管理审计与业务写入同事务，失败审计沿原回滚后路径。                                                         | 用可信操作人、Credential/Grant 公开标识和 request id 核对；管理详情消费 Accounts 审计。                                                                                               |
| Credential 访问          | API/MCP 使用独立入口，Web 字段与渠道决策记录访问，事件写入失败由运行日志承接。                                                                                | 识别前拒绝仍可关联服务端渠道和 request id；字段级记录按 action，C2 区分可信 mode/type 和客户端自报元数据。                                                                            |

## A5 · 功能和 SQL

当前 `dev` 与记录的工作区补丁通过 137 项定向 ExUnit，2 项跳过，0 项失败。ExUnit 用时 24.1 秒，含一次性库建库与启动共 40.71 秒。覆盖 Passport 测试目录、诊断域和 GraphQL 读取、Command Receipt、Ticket rebuild、Analysis GraphQL、旧 API token。五次采样使用一个社区、一篇文章和一个事件，比较 owner/root 与 outsider。当前进程 Ecto telemetry 统计实际 SQL，耗时为中位值，单位毫秒。GraphQL 使用 Absinthe 入口，计时包含解析与结果组装。

| 入口                            |         SQL 数 |    数据库耗时 |      入口耗时 | 结果                               |
| ------------------------------- | -------------: | ------------: | ------------: | ---------------------------------- |
| Global Scope 与单 action        |              1 | 0.157 / 0.135 | 0.250 / 0.168 | 授权 / 拒绝                        |
| Community Scope 与单 action     |              2 | 0.347 / 0.191 | 0.439 / 0.275 | 授权 / 拒绝                        |
| Article Scope 与单 action       |              2 | 0.359 / 0.265 | 0.435 / 0.342 | 授权 / 拒绝                        |
| 联合 Scope，依次判定三层 action |              1 | 1.121 / 0.150 | 1.202 / 0.245 | 授权 / 拒绝；由 users 联合权限三表 |
| 诊断列表                        |              6 |         4.534 |         7.832 | 成功                               |
| 诊断统计                        |              6 |         2.109 |        10.138 | 成功                               |
| 诊断详情                        |              6 |         1.083 |         4.455 | 成功                               |
| 按 login 过滤                   | 首次 8，后续 6 |         6.876 |        15.638 | 成功；首次多两条 users 查询        |

前三个诊断读入口各有两条 communities、一条 Global、一条 Community admin、一条事件读取和一条读取审计 INSERT。结果来自少量夹具，日志首个请求包含冷启动。Scope 断言见[定向测试](../../backend/api/test/groupher_server/cms/passport/loaded_scope_test.exs)，日志 GraphQL 覆盖见[社区日志测试](../../backend/api/test/groupher_server_web/query/cms/community_logger_test.exs)。原始采样保存于快照目录。

待补测分配给首次影响该入口的批次。B1 补社区统计显式传 Scope、Gate 编辑入口和受限凭据复用；C1 补 Command 首次、重放、待确认及 Ticket 成功、回滚、重试的逐路径 SQL、耗时和后台 Job 独立采样；C2 补 Credential 字段、Grant 与 MCP 分析入口。专项历史共享额度证据保留，B2 在重命名后重跑。先完成集成基线的编译与定向回归，再用相同夹具作批次对照。

## 集成与批次验收

- **集成基线** 取 `46a15b47c` 与 `39e7c00b2`，叠加当前 Scope 命名补丁和上表冲突处理。结果应用到当前 checkout，已有暂存区原样保留。编译及空库回放后 169 项定向 ExUnit 通过，2 项跳过，0 项失败。ExUnit 用时 35.8 秒，含编译和迁移共 119.69 秒。MCP TypeScript 测试 15 项通过。保留专项 checkout 原有凭据界面补丁。
- **B3 贡献和发布限流前缀** 在专项结构克隆库逐表写入一条样本，升级至 `20261214000000`、回滚、再次升级。三张表的数据指纹、表/索引/序列 OID 及约束 OID 一致。另一独立库从空库执行全部迁移并运行贡献、Docs 发布贡献与发布限流的域和 GraphQL 测试，36 项通过，0 项失败。ExUnit 用时 3.7 秒，含迁移和启动共 20.12 秒。已保存升级前的可恢复备份。
- **B1 Passport 独立** 权限记录迁入 `passport.global_passports`。全局与成员职责拆分后，三层 Scope SQL 为 1/2/2，联合 Scope 仍为 1。社区活动统计从 3 条降至传入 Scope 时的 1 条。已加载 Scope 的凭据上限判定为 0 条 SQL。 [Passport 验收](evidence/observer-passport/passport.md)
- **B2 Accounts 前缀** 保留既有数据、约束、触发器和共享额度。独立数据库升级、回滚、恢复及跨 BEAM 配额均通过。 [Accounts 前缀验收](evidence/observer-passport/accounts-prefix.md)
- **C1、C2 Observer 采集与凭据** Command、Ticket 写入与读取审计进入 Observer。凭据改用 `mode/type`，管理审计归 Accounts，访问审计归 Observer。 [诊断验收](evidence/observer-c1.md) · [凭据验收](evidence/observer-passport/credential-access.md)
- **D1、D2 Findings** 两类社区 Detector 和社区页面接入。 [检测器验收](evidence/observer-d1.md) · [社区权限与证据测试](../../backend/api/test/groupher_server_web/query/cms/community_findings_test.exs)
- **E1、E2 MCP Insights** 托管工具调用写入 Observer，平台全局权限可从 Findings 下钻 Traces。固定样本 100 条，15 条参数异常的聚合与证据一致。 [协议实验](evidence/observer-passport/mcp-phase-0.md) · [实际 Worker、Auth、Phoenix 与前端验收](evidence/observer-passport/mcp-insights.md)
- **当前工作区主开发库** 已在同一 checkout 备份并恢复至隔离副本，副本及原库均由 817 条迁移升级至 864 条，最后版本 `20261214000600`。升级完成时共有 92 个账户、30 个社区。升级前备份保留在实施快照的私有临时目录。

### Dev Hub 浏览器验收

主 checkout 启动 Dash、Community、Auth 和 Phoenix，使用三份独立的临时浏览器会话，从实际页面和 GraphQL 查询读取固定验收数据，覆盖展示、授权和筛选。随后在同一 Dev Hub 以实际 Worker 调用和实际 Dash 凭据操作补验写入路径。

| 会话                                          | 页面                            | 观察结果                                                                                                                         |
| --------------------------------------------- | ------------------------------- | -------------------------------------------------------------------------------------------------------------------------------- |
| `community-lead`，Home 社区 Lord              | `/home/logs`                    | 默认 Findings。打开 Ticket 投影异常，核对失败次数与待恢复变更，打开证据原始事件并核对 HTTP 请求标识。切到 Events，可找到该事件。 |
| `log-reader`，仅 Home 日志读取权限            | `/home/logs` 和 `/mcp-insights` | 能读 Home 发现。直接带 login 筛选时不给出证据。直接进入平台地址显示权限拒绝，Traces 入口隐藏。                                   |
| `platform-reader`，仅全局 `mcp.insights.read` | `/mcp-insights` 和 `/home/logs` | 在 100 条样本中找到 15 条参数错误。打开证据并进入单条 Trace，刷新仍保留同一调用标识、检测窗口和入库截止点。Home 社区发现不可见。 |

固定样本验收后回收会话和角色，清理 100 条合成 MCP 调用及合成 Ticket 事件，并重新计算该社区发现。截图保存在当前 checkout 的 `.playwright/`。

- **MCP 整链** 通过当前 Dev Hub 登录、授权和 PKCE 换码。1 次成功和 6 次参数拒绝实际入库。同一环境的 Oban 定时检测生成 Finding，并在 Dash 下钻到真实 Trace。撤销后再次调用返回 401。 [MCP 整链验收](evidence/observer-passport/mcp-insights.md#dev-hub-整链验收)
- **社区 Command** 在独立测试社区通过 Dash 发布 Post。在同一社区的日志 Events 打开实际 `command.committed`，核对提交状态和 HTTP 请求标识。 [发布到日志](evidence/observer-c1.md#dev-hub-发布到日志)
- **社区 Ticket** 通过真实入口建单与发布，在独立夹具上运行实际 Worker 并触发一次失败。日志保留失败与 Ticket 输入，Dash 从 Finding 下钻到同一条事件。托管 Oban 重试成功，定时检测将原 Finding 移入历史，证据显示 `recovered`。 [社区检测验收](evidence/observer-d1.md)
- **凭据管理** 通过 Dash 签发、轮换和撤销 API 与 MCP 凭据，验证新增、修改和撤销 Grant 对实际读请求的影响，逐请求核对管理与访问审计。 [Credential 验收](evidence/observer-passport/credential-access.md)
- **Agent 反馈实验** 真实 Codex 在隔离环境完成五类任务，采样期间没有主动反馈。显式触发的反馈可关联原调用。产品化及发布验收按后续功能安排推进。 [Phase 0 取证](evidence/observer-passport/mcp-phase-0.md)

### 最终回归

最终版本在三个独立 PostgreSQL 测试库中执行全量 ExUnit（`--partitions 3 --seed 0 --max-cases 8`）。共 3,367 项通过，0 项失败，45 项跳过，1 项排除；耗时最长的分片用时 296.1 秒。最终运行覆盖 Seed 全局权限的 Passport 写入入口，并在并发测试中核对锁顺序和回滚。

Dash 类型检查、39 项社区 Logger 前端测试、6 项平台 Insights 前端测试、20 项 MCP TypeScript 测试，以及 GraphQL 生成、Gate 合同和 `pnpm docs:check` 均通过。

### F 批本地验收

当前 Dev Hub 进一步应用至 868 条迁移，终点 `20261214001000`。真实托管 Worker、Auth 与 Phoenix 隔离链路验证了反馈待入库、接受、重复提交与读回。当前 Dev Hub 的 Chrome 验证了平台读写权限、版本复查、工单复发后人工重开，以及从签名预览发布反馈帖。生产阶段另行验证。 [F 批运行合同与实测](evidence/observer-passport/mcp-insights-followup.md)
