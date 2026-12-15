# C2 · 凭据字段及访问审计

应用代码、GraphQL 与 Dash 同步使用 `mode` 表示 API 或 MCP、`type` 表示手动签发或 OAuth。账户授权仍落在 Accounts。Observer 每条访问事件保留可信 mode，只有凭据验证通过后才记录 type。认证前拒绝、入口拒绝和根字段决策共用 [访问审计入口](../../../../backend/api/lib/groupher_server/observer/credential_access.ex)。

两个 HTTP 请求头 `X-Groupher-Client` 和 `X-Groupher-Client-Version` 仅作诊断，分别限制为 80 和 40 个 ASCII 标识字符，过滤格式完整的手动凭据。API 的 HTTP 来源由路径确定。MCP OAuth 请求经授权服务的委托链确认 HTTP，源站无法确认手动 MCP 凭据对应的 Agent 传输方式时留空。访问审计写入失败保留原请求结果。成功管理审计与签发、授权、撤销和轮换在同一事务写入，回滚后的失败记录尝试独立写入。

## 数据库切换与恢复

迁移 `20261214000400` 对现有凭据列作原地重命名，原 `type` 改为 `mode`，原 `source` 改为 `type`。新列沿用凭据、Grant、索引和约束的数据库对象身份。PostgreSQL 约束名称需要显式 DDL，分别将 `credentials_type_check` 改为 `credentials_mode_check`，将 `credential_source_shape` 改为 `credential_type_shape`。

原管理和访问流水缺少可信的 mode/type，原样保留在 `accounts.credential_audit_events_history` 与 `accounts.credential_request_events_history`，不导入现行查询表。新流水写入 `accounts.credential_management_audits`、`observer.credential_access_events`，按发生时记录可信信息。迁移只向前执行，数据库级回退使用迁移前备份；执行回退前需要保全切换后新增的流水。

## 本地验收

- 从已经应用 C1 的隔离 PostgreSQL 14.23 克隆演练，迁移版本从 `20261214000300`（861 条）推进到 `20261214000400`（862 条）。三类凭据各一条，覆盖手动 API、手动 MCP 和 MCP OAuth。新结构下原 token 可在所属渠道验证，跨渠道使用被拒，OAuth 保留授权和原 ID，凭据与授权行指纹、表 OID 一致。
- 两张旧审计表的行数与指纹保持一致。运行 Accounts 失败审计及 Observer 准入入口写入新表，验证可记录可信 mode/type，识别前拒绝的 type 为空。从迁移前逻辑备份恢复到另一隔离库，数据库版本和行指纹与迁移前一致。
- 从空库重放并通过 40 项定向后端测试，ExUnit 用时 4.7 秒。覆盖 API/MCP 准入、Grant 管理、Lord 交接、凭据撤销、失败审计和双池额度。真实 OAuth E2E 随 E1 入口的 4 项联调通过，用时 7.5 秒。
- Dash TypeScript 检查、Absinthe SDL 导出和前端 GraphQL 实际生成通过。凭据界面、有效期与页面 GraphQL 测试共 30 项通过。

### Dev Hub 真实浏览器

在当前工作区的 Dev Hub，通过正式 Auth 会话和 Chrome 使用独立测试社区 `c2-credential-dash`。Dash 的 API Tokens 与 MCP 页面均验证了签发、一次性展示、刷新后的列表、保存授权、轮换、撤销授权与撤销凭据。MCP 凭据还验证了先签发仅身份凭据，再补授社区的流程。轮换后旧凭据返回 401，新凭据沿用原授权并可读取。撤销授权后 API 返回权限错误 `4353`、MCP 返回 403，撤销凭据后两个入口均返回 401。

通过 Dev Hub 只读查询，Accounts 管理审计的 12 条记录与两个手动凭据的签发、授权创建与保存、轮换及两种撤销一一对应，保留操作者和权限前后值。Observer 按 11 个真实请求 ID 核对准入结果，确认已识别凭据记录 `manual`，拒绝失效凭据时 `type` 为空，API transport 为 HTTP，手动 MCP transport 为空。原始脱敏证据保存在 `.playwright/c2-credentials-browser.json`、`.playwright/c2-credential-management-audits.tsv` 和 `.playwright/c2-credential-access-audits.tsv`。

本轮测试账号已关闭，专用社区已归档，复查未撤销凭据为零。测试历史和审计按本地夹具清理规则保留。

## SQL 采样

固定一社区、一位 Lord 和两份手动凭据，分别经 Phoenix `/api/graphql` 与 `/mcp/graphql` 读取同一分析字段。每入口执行五次，把 Ecto 并行预加载计入指标。表中耗时为四次暖请求的中位值，单位毫秒。B2 采样使用 C1 之前的集成树与 B2/B3 变动，C2 采样使用本次工作区。

| 入口         | 暖请求 SQL 数 B2 / C2 | 数据库耗时 B2 / C2 | 入口耗时 B2 / C2 |
| ------------ | --------------------: | -----------------: | ---------------: |
| API 分析查询 |               13 / 13 |      2.966 / 3.450 |    4.532 / 5.420 |
| MCP 分析查询 |               14 / 14 |     27.655 / 5.506 |   29.882 / 8.167 |

每次查询均含一条 Credential、Grant、用户 SQL 和一条访问审计 INSERT。MCP 多一条额度 UPSERT。其余为社区与 Dashboard、Lifecycle 和 Passport 查询。首次各多一条凭据使用时间 UPDATE。少量采样仅用于对照查询结构与正确性。
