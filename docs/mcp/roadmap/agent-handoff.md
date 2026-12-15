# Groupher 产品 MCP 分批实施任务

> 以下实施记录和文件路径对应专项提交 `39e7c00b2`。后续目录及字段调整见[模块指南](../README.md#目录与职责)。

## Observer 接入交接

1. 先核对目标提交已有五个工具、专用查询客户端和受限 actor。早期批次的分支与环境只用于追溯。
2. 按[跨模块计划](../../migrations/observer-passport.md#分批执行)核对共享权限、诊断表及 Findings 是否就绪。采集可先验证 SDK 回调前拒绝、Worker 投递和后端请求关联。
3. 按 [Insights 子任务](insights.md#分批执行与验收)依次交付调用记录、Traces、MCP Detector 和 Findings 下钻。用固定 100 条调用验证占比、去重和脱敏。平台管理员与社区管理员分别验收。
4. [生产待验项](remaining-work.md)沿用托管交付清单。每次交接明确基线、改动、测试结果和仍待验证的环境。

## 原产品 MCP 交接记录

剩余实施步骤、验收命令和发布边界见[五个只读工具的交付清单](remaining-work.md)。

> 状态：第一批已完成；第二批本地实现已完成并按统一 Credential/Grant 模型重构（2026-12-11），第三批已在本地打通 HTTP、OAuth、专用委托和连接断开与业务授权撤销，公开部署待验收，见[远程托管](remote-hosting.md)。以下保留批次边界、分工建议与验收清单；实际结果和限制见[分批方案](sdk-and-mcp.md#第二批实施记录)。第二批固定查询未做到单一来源，MCP 使用专用固定查询客户端而非公开 SDK 业务方法；该偏差已记录在实施记录中。

请按派发给你的批次工作。先读仓库 `AGENTS.md`、[授权与字段准入合同](../authorization.md)和[分批验收方案](sdk-and-mcp.md)。seed 使用正式 TS SDK，产品 MCP 使用专用固定查询客户端，让 MCP 以独立凭据和渠道策略访问后端。下面的并行项是多人分工建议；分支、worktree、共享 Dev Hub 切换、提交和推送遵循本次派发的授权。

## 第一批：共享 SDK 和 seed

第一批的实现基线见[分批方案](sdk-and-mcp.md)。

安装依赖或编译前按 [GrStack worktree 依赖准备](../../../.agents/skills/grstack/SKILL.md#准备-worktree-依赖)检查。运行真实 seed CLI 前核对 Dev Hub 的 checkout 与数据库归属；若需切换共享运行时，先说明目标和恢复方式，另行取得授权。

1. 先将 `packages/content-publisher`、`@groupher/content-publisher` 改名为 `packages/publisher`、`@groupher/publisher`，同步引用。建立 `backend/api/sdk` workspace，约定正式 GraphQL 方法、Publisher 请求接口及宿主注入的 endpoint、凭据和传输方式。
2. 接口确定后可并行迁移两条链路：一人负责社区、管理员、用户和工作副本 GraphQL 请求，一人负责文章与评论的 Publisher 请求。由一人维护 SDK 公共导出、workspace 配置和 lockfile。seed 保留本地账本、CI 与 Portless 传输、别名及恢复流程。
3. **验收**：检查真实 tarball 排除 `dev/gql/`，在 checkout 外安装并执行正式操作。按 [seed 手册](../../../backend/api/dev/seed/README.md)验证邀请、草稿、发布、评论、回复、身份不匹配、重试及待确认结果恢复。跑受影响包检查并核对改名引用。管理员邀请属于 seed，MCP 继续关闭该操作。

## 第二批：统一凭据、本地专用入口与只读工具

1. 先验收第一批 SDK。按合同确定 Credential/Grant 记录、统一管理 operation、专用凭据验证接口及固定查询文档的唯一来源。Phoenix 缺省关闭，关闭时直连源站返回 503。统一模型切换时旧 API 凭据须重签，来源迁移时保留统一模型下的 API 凭据并撤销已有 MCP 凭据。迁移合同（专项提交 `docs/auth/credential-grant-model.md`）
2. **后端管理**负责授权存储、Lord 管理用例、浏览器管理字段与审计。**后端请求链**由同一人贯通专用路由、认证、同源 context、`credential`/`grants` actor、Passport 上限与查询匹配。**Dash**负责合同指定管理页的授权选项、签发、列表、撤销。**TS MCP**负责 stdio、工具列表与调用、变量和错误映射。接口确定后四项可并行；Dash 与工具先按合同开发，最终联调使用真实后端。一人负责共享 schema、生成物和集成顺序。
3. **管理验收**：逐行执行[管理矩阵](../authorization.md#管理入口准入矩阵)，覆盖四个操作、Lord 交接、跨社区拒绝、空能力签发、一次性明文、轮换与审计。单独核对 `name`、`prefix`、`token_digest` 的存储及可见性。
4. **请求验收**：用隔离测试库执行[四组授权用例](../authorization.md#第二批授权验收)。同一用户的正常与空能力对照同时跑 Passport 单测和真实请求；撤权用例独立验证用户确实失去分析权限。逐项验证五种查询变体、甲的凭据搭配乙的三种 cookie、跨社区与跨入口凭据、服务委托拒绝和双向独立撤销。同时声明 API 和 MCP 入口时拒绝构建 actor。
5. **端到端验收**：通过 Dev Hub 使用 Dash 签发专用授权，用支持 stdio 的 MCP 客户端发现工具、读取身份摘要和获准的分析数据，再从 Dash 撤销并验证下一次调用失败。后端变更按仓库流程记录实际 SQL、调用次数和耗时。

## 第三批：远程托管与渠道治理

1. 第二批真实请求与端到端验收通过后，确定远程登录、用户委托、渠道策略和计数语义。可并行实现 HTTP MCP 宿主与 route-contract／Edge 转发、Phoenix 的渠道名单与额度；先约定可信身份来源和请求关联方式。
2. **验收**：远程双账号登录并验证权限、过期和重试；分别耗尽 API 与 MCP 额度，另一渠道仍可用。验证开关、允许名单、拒绝优先、名单放行后仍受 Passport 限制。直接访问专用后端也受相同治理，一次业务请求只扣一次 MCP 额度。
3. Publisher 写工具留到单独获准的后续批次。开放前验证委托转换保留原授权及社区范围，并验证写入幂等。

每批交付时列出实际变更、运行的命令与结果、尚未验证的条件。按完成情况更新现行文档；将工作区实现、本地验收和生产上线分别记录。

生产绑定、预注册及回退见 Worker 发布手册（专项提交 `backend/mcp/README.md`）。
