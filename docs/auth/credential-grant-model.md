# Credential、Grant 与 Passport

> 状态：in-progress
>
> 定稿：2026-12-11（内容按 executable 标准冻结）
>
> 当前进度：后端表、迁移、`Accounts.Credentials`、Actor/Passport、统一管理 GraphQL、Dash 第三方凭据页和 API/MCP 入口已切换到 Credential/Grant；旧 `api_tokens`/`mcp_authorizations` 表、字段、模型和页面已删除。P1 grant mutation 错误映射、失败审计、Dash 权限/空 grant/错误展示、MCP 固定操作拒绝审计与迁移/索引细节已处理；统一模型已验收 Dash 签发与撤销、五个工具的 stdio 调用和 Phoenix 用户撤权。已在本地隔离库验证旧 API 凭据切换、备份恢复、来源迁移与额度 SQL。首版验收以统一凭据模型为准。[演练记录](../migrations/evidence/mcp-credentials/2026-12-12.md)
>
> 关系：MCP 的工具发现、动态选集和字段准入继续以 [MCP 授权与字段准入合同](../mcp/authorization.md) 为准。本文记录凭据和 Passport 上限的数据来源。正式操作范围及切换流程见 [Public Contract V2.1](../migrations/public-contract-simplification.md)。

## 改造前的问题与限制

### 模型层

- **一枚凭据只能绑定一个社区。** `ApiToken` 和 `McpAuthorization` 都把 `community_id` 放在凭据行上。客户端要访问 A、B 两个社区，只能签两枚 token；管理、轮换、审计和客户端配置都按社区翻倍。
- **凭据同时承担“身份”和“授权”。** 凭据行既回答“这是谁”，又回答“能做什么”。没有独立的 grant 概念，无法表达“这张卡是 Alice 权限的子集”，也无法在审计里区分“用户本来就有”与“这张卡被额外授予”。
- **权限变更只能靠 Passport 二次兜底。** 用户在凭据签发后被降权或退出社区，凭据上的 `permissions` 仍然是旧值；实际是否允许完全取决于 Passport 是否再查一次用户当前权限。这个交集是隐式的，容易在新增入口时漏掉。
- **撤销粒度只有整枚凭据。** 不能只撤销某个人在 A 社区的授权而保留 B；轮换也只能撤销整枚 token 再重新签发，客户端必须整体切换。
- **API 与 MCP 是两套模型。** `ApiToken` 和 `McpAuthorization` 各有表、Context、Workflow、GraphQL 字段、Dash 页面和测试。相同的 Passport 上限逻辑写了两遍，字段、错误和审计容易漂移；修一个渠道时经常忘记另一个。
- **Actor 状态会随渠道增长。** 现在 Actor 用 `api_token` / `mcp_authorization` 两个字段表达凭据，Passport 的 `token_permits?` 也按字段分支。每接一个渠道就多一个字段、多一个状态、多一个 `nil` 组合，服务委托产生的空凭据状态还会和普通用户混在一起。
- **管理审计不完整。** MCP 授权有 `issuer_id`，API token 没有；API token 的签发人只能从 `user_id` 推断。没有 grant 级别的创建、修改、撤销记录，无法回答“谁在什么时候把 A 社区的某个 action 加到了这张卡上”。
- **身份摘要和空能力是特例。** `current_user` 靠“没有社区”走特殊路径；没有 grant 的凭据无法自然表达为“有效但没有社区权限”，只能靠空 permissions 或空字段组合。
- **命名不统一。** 模型里出现过 `kind` 与 `type` 混用，公开函数出现过 `get_` 前缀；现有 lint 没有这两条规则，靠 review 记忆。

### 对 API 的限制

- 一个 API token 只能服务一个社区。多社区集成要为每个社区签一枚 token，客户端要维护多套 Bearer 配置。
- 跨社区请求在认证层就被 `community_id` 挡住，无法用同一枚 token 做多社区只读集成。
- 只能整枚撤销；不能按社区收回权限，也不能在不换 token 的情况下调整某个社区的 action。
- API token 的字段准入、管理页面和测试与 MCP 各有一套，新增开放字段时要同时改两条链路。

### 对 MCP 的限制

- MCP 凭据同样绑定单社区；同一台机器上的 Cursor/Claude 要访问多个社区，需要配置多个 MCP server 或多个 token。
- MCP 授权和 API token 是两张表、两个管理入口；未来接远程 MCP 或 OAuth 时，会再出现第三套凭据模型。
- 工具发现、固定查询和 Passport 上限都围绕“单社区凭据”设计；跨社区只读工具没有自然的凭据表达。
- 空能力授权、身份摘要和普通分析授权混在同一张表里，管理面难以区分“身份凭据”和“社区凭据”。

### 对后续迭代的限制

- 接 OAuth、Agent、CLI 或新的第三方渠道时，没有可复用的 credential 抽象；每接一个渠道都要新增表、Actor 字段、Passport 分支和管理页面。
- 新增一个 action 时，除了 Catalog 和 Passport，还要考虑两个渠道的凭据字段、Dash 选项和测试。
- 管理 UI 按渠道复制；权限矩阵、空能力、撤销和审计的行为容易不一致。
- 迁移新渠道时没有统一的 grant 数据，无法做跨渠道的权限盘点或批量撤销。

## 术语与不变量

| 概念          | 职责                                               | 不负责                                  |
| ------------- | -------------------------------------------------- | --------------------------------------- |
| token 字符串  | 证明“我是哪个 credential”                          | 不编码社区、权限、grant                 |
| credential    | 一张凭据：所有者、类型、名称、有效期、撤销状态     | 不存 `community_id`、不存 `permissions` |
| grant         | 这张凭据在某个社区被允许的 action 集合             | 不替代用户当前权限                      |
| request scope | 本次请求要操作的社区                               | 不由 token 隐含                         |
| Passport      | 最终判定：用户当前权限 ∩ grant                     | 不存储 grant，不自行扩大授权            |
| actor         | 一次请求的可信身份快照：用户 + credential + grants | 不从浏览器 cookie 或未验证请求回退      |

必须保持的不变量：

1. token 字符串不携带授权声明；服务端通过摘要查 credential。
2. credential 不绑定社区，也不保存权限。
3. grant 必须显式包含 `community_id` 和 `permissions`。
4. 每次社区请求必须显式选择社区；没有对应 grant 即拒绝。
5. 有效权限 = 用户当前权限 ∩ grant 权限；两者都通过才允许。
6. 无凭据分支只允许普通用户、种子和明确登记的服务路径；不能用“没带 token”绕过 grant。
7. 凭据类型与入口绑定：API 凭据不能调用 MCP 入口，MCP 凭据不能调用 API 入口。

## 现状

```text
Bearer token
  │ 摘要查表
  ▼
credential（api_tokens / mcp_authorizations）
  ├─ user_id
  ├─ community_id = A
  └─ permissions = { analysis.web.read: true }
  │
  │ 请求里 community = A
  ▼
Passport
  ├─ 用户当前在 A 是否有该 action
  ├─ credential.community_id == A
  └─ credential.permissions[action] == true
```

相关实现：

- [Actor](../../backend/api/lib/groupher_server/auth/actor.ex)
- [Passport](../../backend/api/lib/groupher_server/passport.ex)
- [Credential 模型](../../backend/api/lib/groupher_server/accounts/model/credential.ex)
- [CredentialGrant 模型](../../backend/api/lib/groupher_server/accounts/model/credential_grant.ex)
- [凭据管理与渠道校验](../../backend/api/lib/groupher_server/auth/credential_management.ex)由 Auth 负责。Accounts 保存凭据并在事务内锁定 CMS 的社区成员事实。

由于 credential 只有一个 `community_id`，认证阶段只能构造一个社区上下文；Passport 本身按 `{:community, community_id}` 判定，可以接受任意社区，但没有“这个 credential 在别的社区也有 grant”的数据。

## 目标模型

```text
accounts.credentials
  id
  user_id          # Passport 使用的用户身份
  issuer_id        # 谁签发，用于管理审计
  mode             # api | mcp
  name
  type             # manual | oauth，管理查询返回 MANUAL | OAUTH
  authorization_id # OAuth 同意 UUID，唯一
  client_id        # OAuth 客户端
  secret_prefix    # 手动签发时展示，如 mcp_ab12
  secret_digest    # SHA-256，不存明文
  expires_at       # NOT NULL
  revoked_at
  last_used_at
  inserted_at
  updated_at

accounts.credential_grants
  id
  credential_id
  community_id
  permissions      # jsonb: action => true
  inserted_at
  updated_at

accounts.credential_management_audits
  id
  credential_id    # 失败创建时为空
  grant_id         # credential 级事件为空
  actor_id         # 操作者；系统事件为空
  community_id     # 无社区操作为空
  mode             # api | mcp
  type             # manual | oauth
  event_type       # credential.create/grant.create/grant.update/grant.revoke/credential.rotate/credential.revoke/credential.create_failed
  permissions_before
  permissions_after
  result           # ok/denied/error
  request_id
  inserted_at

monitor.credential_access_events
  id
  credential_id    # 无效 secret 时为空
  grant_id         # 无命中 grant 时为空
  community_id     # 身份摘要/无效 secret 时为空
  mode             # 来自 API 或 MCP 服务端入口
  type             # 已验证凭据的 manual / oauth，未识别留空
  transport        # 可验证时填 http / stdio
  client           # 有限字符集的自报名称
  client_version   # 有限字符集的自报版本
  action           # 无效 secret 时为空；身份摘要为 identity.read
  result           # allow/deny
  reason           # invalid_secret/identity/no_grant/permission_denied/...
  request_id
  inserted_at
```

约束与索引：

- `credentials.secret_digest` 唯一索引；认证入口按摘要查找，唯一索引同时阻止重复 secret。
- `credentials(user_id)`、`credentials(issuer_id)` 索引；列表排序需要 `(inserted_at DESC, id DESC)`，并按 `mode` 过滤补 `(mode, inserted_at DESC, id DESC)`，按 owner 过滤补 `(user_id, inserted_at DESC, id DESC)`。
- `status` 是计算值：`REVOKED` 用 `(mode, inserted_at DESC, id DESC) WHERE revoked_at IS NOT NULL` 部分索引；`ACTIVE`/`EXPIRED` 用 `(mode, expires_at) WHERE revoked_at IS NULL`，`EXPIRED` 走 `expires_at <= now()` 范围。不要为 `status` 建表达式索引，`now()` 不是 immutable。
- `credential_grants(credential_id, community_id)` 唯一；`credential_grants(community_id, credential_id)` 索引，支持按社区分页，不能只依赖前者。单 grant 撤销是硬删除该行，历史由审计保留；撤销后可以重新 `addCredentialGrant`。
- `credential_management_audits(credential_id, inserted_at)`、`(grant_id, inserted_at)`、`(actor_id, inserted_at)`、`(request_id)` 索引；`credential_access_events(credential_id, inserted_at)`、`(request_id)`、`(community_id, inserted_at)` 索引。
- `credential_grants.credential_id` 外键指向 `credentials(id)`，`ON DELETE CASCADE`；`community_id` 外键指向社区表，`ON DELETE RESTRICT`。
- `credentials.user_id`、`issuer_id` 外键指向用户表，`ON DELETE RESTRICT`；不允许删除仍有 credential 的用户。
- 审计两张表不建指向 credential/user/community 的外键，只存 ID，避免删除主体时级联删除审计；`credential_id` 在 `credential_management_audits` 可空，用于创建失败。
- `credentials` 的 user_id、issuer_id、mode、type、name、expires_at、inserted_at、updated_at 必填。手动签发要求 secret_prefix 和 secret_digest，授权 ID 与客户端为空。OAuth 仅允许 MCP，要求授权 ID 和非空客户端，两个 secret 字段均为空。迁移 `20261212000000` 保留 API，统一撤销来源无法核实的旧 MCP，手动凭据重签，OAuth 重新同意。
- `credential_grants.credential_id`、`community_id`、`permissions`、`inserted_at`、`updated_at` 均 NOT NULL；`permissions` 使用 `jsonb_typeof(permissions) = 'object'`，应用层再校验 action 白名单和布尔值。
- `credential_management_audits.event_type`、`result`、`request_id`、`inserted_at` NOT NULL；`permissions_before/after` 可为空，但非空时必须是 JSON object；`credential_access_events.credential_id`、`community_id`、`action`、`grant_id` 可空，`result`、`request_id`、`inserted_at` NOT NULL，`reason` 可空。
- `credentials.expires_at` 非空；`credential_management_audits` 和 `credential_access_events` 只追加，不更新；保留期单独配置。

模型不变量：

- `mode` 使用 `api` / `mcp`，`type` 使用 `manual` / `oauth`。OAuth 使用 `mode=mcp` 与 `type=oauth`，复用 grant 表。
- grant 的 `permissions` 只保存 action 布尔值，不保存角色名；角色和用户权限仍由 Passport 的用户侧数据决定。
- 一个 credential 可以没有 grant：它只能读取身份摘要，不能读取任何社区数据。
- 一个 credential 可以有多个 grant；单社区只是“只有一个 grant”的特例，不单独建字段。
- `issuer_id` 与 `user_id` 分离，记录“谁签发”和“以谁的身份使用”。当前仍要求签发人等于所有者；字段为后续 Lord 代发和审计保留。

C2 原地切换已认证凭据的 `mode/type` 字段并保持有效授权。访问事件进入 Monitor，管理审计仍由 Accounts 在变更事务内写入。历史流水缺少可信的渠道和签发类型，保留在各自的历史表，在新表中从切换之时开始统计。[C2 迁移与验收](../migrations/evidence/observer-passport/credential-access.md)

## 认证与 Passport

目标请求流程：

```text
Authorization: Bearer <secret>
  -> 按入口选择 api / mcp credential 表
  -> SHA-256(secret) 查 credential
  -> 校验 mode 与入口一致
  -> 校验 revoked_at / expires_at
  -> 读取 credential_grants
  -> 取请求社区，找对应 grant
  -> Passport 校验用户当前权限
  -> allow / deny
```

- `Actor` 持有 credential 和 grants，不再持有单个 `community_id` 或 `permissions`。
- `token_permits?` 只做“按请求社区选 grant，再判断 action 是否在 grant 内”；没有 grant、action 缺失、依赖不完整都返回 false。
- 用户当前权限仍然由 Passport 的用户侧数据判定；grant 只是上限，不能替代用户权限。
- `last_used_at` 在认证成功后条件更新，5 分钟内同一 credential 只写一次：
  `UPDATE credentials SET last_used_at = now() WHERE id = ? AND (last_used_at IS NULL OR last_used_at <= now() - interval '5 minutes')`。
  本节点缺少采样时立即尝试写库，已有采样用单调时钟比较间隔。条件更新成功执行后才缓存采样时间；数据库异常保留重试机会。
  写失败不影响请求，也不参与授权判定；多实例并发不会产生高频写。
- `AuthorizeApiField` 根据 API 根字段声明和请求社区匹配预载 grant，用同一条记录判定准入并交给 `CredentialFieldAudit`。MCP 通过公开合同准入后，在 resolver 前关联其 action 与 grant。Passport 判定用户当前权限并传递拒绝原因。字段结束后由 `CredentialFieldAudit` 写结果。入口提前拒绝的请求由对应入口记录，普通网页请求跳过凭据审计。
- 每个受保护 root field 写一条 `credential_access_events`，记录 request ID、credential、命中的 grant（没有则为空）、社区、action、reason 和 allow/deny；不按字段树逐层写。`action` 统一为命中的 Passport grant action（如 `analysis.web.read`），不是 GraphQL 字段名；身份摘要记 `action=identity.read`。无效 secret、固定操作校验失败（社区不匹配、operation 不在 allowlist）也记 deny；固定操作的 malformed/batch 请求按 400 拒绝，不记成授权拒绝。它是请求级审计，不替代管理事件。

| 请求事件路径                      | result / reason                                   | action 与关联                                      |
| --------------------------------- | ------------------------------------------------- | -------------------------------------------------- |
| 分析字段通过                      | allow / ok                                        | `analysis.web.read`，记录准入时命中的 grant 与社区 |
| MCP 身份摘要通过                  | allow / identity                                  | `identity.read`，无社区、grant                     |
| API 未命中社区 grant              | deny / grant_missing                              | 字段声明的 action，无 grant、社区 ID               |
| API 命中 grant 但缺 action        | deny / permission_denied                          | 字段声明的 action、命中的 grant 与社区             |
| Passport 拒绝当前用户或凭据的能力 | deny / passport_denied                            | 登记的 action、匹配的 grant 与社区                 |
| MCP 固定文档匹配但社区不匹配      | deny / community_mismatch                         | 分析操作的 `analysis.web.read`，无 grant、社区 ID  |
| API 未开放字段或 MCP 未登记操作   | deny / field_not_allowed 或 operation_not_allowed | 无可信 action 或匹配的 grant                       |
| 凭据验证失败                      | deny / invalid_secret                             | 无 credential、grant、社区 ID 或 action            |

上述事件都关联 Phoenix 生成的 request ID，认证成功的事件关联 credential ID。请求事件存储返回错误或抛出异常时，记录带 request ID 的错误日志，保留原响应。专用入口保留访问日志，关闭文档和变量的调试输出。

- 撤销 credential/grant、修改 permissions、轮换 secret 后立即失效；不在请求路径上做长缓存，短缓存必须在写操作时失效。
- 无凭据分支只允许普通用户、种子和明确登记的服务路径；不能把“没有 grant”解释为“没有限制”。

## 改造后解决了什么

### 身份与授权分离

- token 只做认证，credential 只表示“哪张卡”，grant 才表示“在哪个社区能做什么”。三者职责不再混在一条记录里。
- Passport 的上限来源从“凭据自带的社区和 permissions”变成“按请求社区选出的 grant”，不会再出现“凭据上写着 A，请求却想访问 B”的隐式矛盾。
- 审计可以分别回答：谁签发了 credential、这张 credential 有哪些 grant、本次请求命中了哪条 grant、用户当前是否仍有该权限。

### 多社区

- 一个 credential 可以有多条 grant，同一枚 token 可以服务 A、B 两个社区；单社区只是只有一条 grant 的特例。
- 每个社区可以独立授权、独立撤销、独立审计；撤销 A 不会影响 B。
- 不再需要为每个社区复制 token、客户端配置和管理记录。

### 权限收窄

- grant 明确表达“这张卡是用户权限的子集”。签发时校验 grant 不超过用户当前权限，使用时再取一次交集。
- 用户被降权、退出社区或 Lord 交接后，grant 不会自动扩大；Passport 仍然拒绝。
- 可以为同一用户签发不同用途的 credential：只读分析、社区资料、身份摘要；每张卡的 grant 不同。

### 生命周期

- 撤销粒度从“整枚凭据”细化到“整枚凭据或单条 grant”。
- 轮换可以只换 secret，不改 grant；调整某社区权限不用换 token。
- 过期、撤销、最后使用时间都在 credential 上统一管理，API 和 MCP 共用同一套语义。

### API 与 MCP 统一

- `ApiToken` 和 `McpAuthorization` 合并为 `Credential`；两个入口只在 `mode`、路由和公开范围上不同，认证、grant、Passport、撤销和审计共用。
- 修一次 Passport 上限逻辑，两个渠道同时生效；新增一个 action 不需要再分别改两套凭据字段。
- 渠道隔离由 `mode` 保证：API 凭据不能走 MCP 入口，MCP 凭据不能走 API 入口，仍然保持“凭据不能串用”。

### 管理面

目标管理 API 统一使用 Credential 语义。所有操作从浏览器管理会话取调用者，不接受客户端传入 `user_id`、`issuer_id`；`createCredential` 仅签发 MANUAL，owner 和 issuer 都固定为调用者。当前不允许 Lord 为其他用户代发。

`mode` 是 credential 的渠道分类，不是权限；管理页的 API/MCP 入口各自固定提交自己的 `mode`，服务端只接受合法枚举，不根据调用来源推断通道。

Web resolver 从当前 GraphQL schema 的 API 开放字段和 MCP 的开放清单解析渠道 action。options 和 create 接收指定渠道的 action；add 和 update 接收两份清单，在原有事务内按锁定的 credential.mode 选择。CMS 将开放项与社区 Catalog 的可授予项、用户当前权限求交集，并校验依赖和最终 grant。

#### 查询

- `credentialCommunities`：返回调用者是 Lord 的社区，供新建表单使用；不返回全站社区。
- `credentialGrantOptions(mode, community)`：返回 `[CredentialActionOption!]!`，每项包含 `action` 和 `requires`（完整依赖闭包，递归展开、去重）。`mode` 必填；服务端在创建、增加和修改时重新校验 `Catalog.requirements`，不能只信客户端提交的 permissions。编辑场景同时返回 grant 当前 permissions；编辑时保留已持久化的锁定项，只替换当前可编辑项。
- `pagedCredentials(mode, community, status, pagi)`：
  - `mode`、`status` 为空表示不过滤；`community` 为空表示调用者可管理范围。
  - 返回 credential 分页，不按 grant 分页；同一 credential 只出现一次。
  - 可见集合 = 调用者 owner 的 credential ∪ 调用者是 Lord 的社区内至少有一条 grant 的 credential。
  - owner 始终能看到自己的全部 grants，包括 `grants: []` 的身份凭据；非 owner 的 Lord 只能看到本社区 grant 所在的 credential。
  - `community` 有值时，credential 和返回的 grants 都限定到该社区；为空时，owner 返回自己的全部 grants，非 owner Lord 只返回其可管理社区的 grants。
  - `canRevokeCredential`：owner 对 `ACTIVE` 和 `EXPIRED` 为 true，对 `REVOKED` 为 false；非 owner 只对 `ACTIVE` 且至少有一条 grant、全部 grants 都可管理时为 true。
  - `unmanagedGrantCount` 只对非 owner 有意义，返回不可管理的 grant 数量；owner 恒为 0。
  - `canRevokeCredential` / `unmanagedGrantCount` 必须按该 credential 的**全部** grants 聚合，不能只用当前页可见 grants 推断；聚合按当前页 credential 批量查询，序列化时仍只返回可见 grants。
  - 每条 `CredentialGrant` 返回 `canUpdate` 和 `canRevoke`：仅 credential 为 `ACTIVE` 时计算；owner 在仍是该社区 Lord 时 `canUpdate=true`；owner 或该社区 Lord 时 `canRevoke=true`；其余 false。UI 不能只靠“是否加载到这条 grant”推断权限。
  - `totalCount` 统计 credential，不统计 grant；过滤用 `EXISTS` 子查询，不用 join 后去重；排序固定为 `inserted_at DESC, id DESC`。
  - 分页只加载当前页 credential 的可见 grants，避免 N+1；不能用“先查当前页再前端过滤 status”替代服务端过滤。
  - `issuer` 用 dataloader 或按当前页批量预加载，不能每张卡单独查一次。

#### 写操作

- `createCredential(mode, name, expiresAt, grants)`：
  - `grants` 是 `{ community, permissions }` 列表；MCP 允许空列表和空 permissions；API 签发至少需要一个社区 grant，每条至少一项权限。
  - 每个 grant 的社区都必须由调用者 Lord；同一个社区不能重复出现。
  - 每个 action 必须对该 `mode` 开放、grantable、调用者当前拥有，且 `Catalog.requirements` 完整。
  - `name` 必须非空且不超过 80 字符；`expiresAt` 必须晚于当前时间；`mode` 必须是合法枚举；`community` 必须存在且调用者为 Lord。
  - credential 与 grants 在同一事务写入；任一 grant 失败则整单回滚；只返回一次明文 secret。
  - 创建失败时，事务回滚后另开事务写 `credential.create_failed`；审计写失败只记日志，不改变原始错误。
  - Accounts 持有凭据事务，在该事务中调用 `CMS.lock_community_lord_memberships/2`。CMS 先按社区 ID 锁定目标社区（`FOR KEY SHARE`），再查询并锁定当前成员事实。跨社区写入按社区 ID 排序获取成员锁，空授权的 MCP 签发锁定一条有效的 Lord 成员关系。[成员锁实现](../../backend/api/lib/groupher_server/cms/communities/admins/lords.ex)
  - 单条 grant 写入依次锁定 credential（`FOR UPDATE`）、目标社区（`FOR KEY SHARE`）、当前 Lord 成员行（`FOR SHARE`）及已有 grant（`FOR UPDATE`）。新增 grant 在 credential 父行锁保护下插入。成员锁与 Lord 交接更新互斥，持续至事务提交。owner 撤销自己的 grant 时依赖所有权，跳过成员锁。

- `addCredentialGrant(id, community, permissions)`：
  - 只有 credential 的 owner 可以调用，且调用者当前仍是该社区 Lord；credential 必须是 `ACTIVE`。
  - 事务内对 credential 行加 `FOR UPDATE`；该社区不能已经存在 grant；唯一索引兜底并发重复。MCP permissions 允许为空，API 至少一项；action、开放集合、调用者当前权限和依赖校验与创建相同。
  - 写一条 `grant.create` 审计事件，返回更新后的 credential。
- `updateCredentialGrant(id, community, permissions)`：
  - 只有 credential 的 owner 可以调用，且调用者当前仍是该社区 Lord；credential 必须是 `ACTIVE`。
  - 事务内对 credential 行加 `FOR UPDATE`；只能替换已有 grant 的 permissions，不能借这个接口新增社区；新增社区走 `addCredentialGrant`。
  - 从锁住的 grant 行保留当前不可编辑项，即使客户端省略也保留。合并本次选择的可编辑项后校验依赖。MCP 允许结果为空，API 结果至少一项；移除 API grant 走显式撤销。
  - 写一条 `grant.update` 事件，保存 `permissions_before` 和 `permissions_after`。
- `rotateCredential(id)`：
  - 仅手动凭据的 owner 可以调用。OAuth、已撤销或已过期的凭据拒绝。
  - 生成新 secret、替换 `secret_digest`/`secret_prefix`，旧 secret 立即失效；grants、owner、issuer、有效期和撤销状态不变。
  - 事务内对 credential 行加锁，避免并发轮换产生两个有效 secret；新 secret 只返回一次。
- `revokeCredentialGrant(id, community)`：
  - owner 或该社区 Lord 可以调用；credential 必须是 `ACTIVE`；事务内对 credential 行加 `FOR UPDATE`，删除该 grant 行，撤销后立即失效。
  - 撤销最后一条 grant 后，credential 变成零 grant 身份凭据，仍归 owner 所有，仍可读身份摘要。
  - 写一条 `grant.revoke` 事件，保存撤销前的 permissions 快照。
- `revokeCredential(id)`：
  - owner 始终可以撤销自己的 credential，即使已经不再是任何社区的 Lord；已撤销时幂等返回，已过期也允许撤销；`canRevokeCredential` 对 owner 的 `ACTIVE`/`EXPIRED` 都为 true。
  - 非 owner 只对 `ACTIVE` credential 允许撤销，必须至少有一条 grant，且能管理该 credential 的全部有效 grants；零 grant 的非 owner 一律拒绝。
  - 服务端必须加载全部 grants 再判权，不能只加载调用者可见的 grants；撤销后所有请求立即失败。
  - 事务内对 credential 行加 `FOR UPDATE`；写一条 `credential.revoke` 事件，并为每条被撤销的 grant 写一条 `grant.revoke`；整卡撤销保留 grant 行作为历史，只置 `revoked_at`，认证先拒绝 credential，不再读取 grants。
- 管理事件一条 grant 一条记录：创建/增加写 `grant.create`，修改写 `grant.update`，撤销单条写 `grant.revoke`，撤销整卡写 `credential.revoke` + 每条 grant 的 `grant.revoke`，轮换写 `credential.rotate`；创建失败写 `credential.create_failed`，grant 变更在预检后因并发返回 `inactive/grant_exists/grant_not_found` 时写 `grant.create_failed/grant.update_failed/grant.revoke_failed`。事件里 `credential_id`、`grant_id`、`community_id` 可为空，但 `event_type`、`result`、`request_id` 必填。
- 请求级审计写 `credential_access_events`：每个受保护 root field 一条 allow/deny，不按字段树逐层写；无效 secret 记 `credential_id/community_id/action` 为空、`reason=invalid_secret`；身份摘要记 `credential_id`、`action=identity.read`、`community_id` 为空、`reason=identity`。请求事件同步写，失败只记日志，不改变 allow/deny；保留 30 天，可配置。

#### 管理权限矩阵

| 主体                  | 可见范围                                         | 修改 grant                 | 撤销单 grant | 撤销整卡              | 轮换 |
| --------------------- | ------------------------------------------------ | -------------------------- | ------------ | --------------------- | ---- |
| owner                 | 自己的全部 credential，含零 grant                | 仅在自己仍是该社区 Lord 时 | 是           | 是                    | 是   |
| 社区 Lord（非 owner） | 本社区 grant 所在 credential，隐藏其他社区 grant | 否                         | 是（本社区） | 仅当能管理全部 grants | 否   |
| 其他登录用户          | 否                                               | 否                         | 否           | 否                    | 否   |

零 grant 凭据没有社区，因此只对 owner 可见、可撤销；非 owner 的 Lord 不能通过任何列表或 ID 操作它。空 permissions 的 grant 不是零 grant：它仍然绑定社区，owner 可在自己仍是 Lord 时修改，Lord 可撤销。

#### Dash 管理页

不新建账号级路由。保留现有「三方集成」入口（当前为 `/$community/third-part/api-tokens`，后续可改名为凭据页），URL 里的社区只作为进入上下文和新建默认值，**不作为列表过滤条件**。

页面显示当前用户 owner 的凭据，以及当前用户是 Lord 的社区里的凭据；不是全站所有 token。跨社区凭据只出现一次，卡内按社区展开 grant：

```text
第三方访问
显示你有管理权限的凭据。新建时默认当前社区。

[全部类型 ▼] [全部状态 ▼]                    [+ 新建凭据]

凭据        类型    签发人    前缀       状态
────────────────────────────────────────────────────
CI          API     alice     grp_ab     有效
  A 社区    analysis.web.read
  B 社区    analysis.web.read, community.read

Cursor      MCP     alice     mcp_cd     有效
  A 社区    analysis.web.read

Identity    MCP     alice     mcp_ef     有效
  （无社区授权，仅身份摘要）
```

- 一行/一张卡 = 一个 credential；卡内每条缩进行 = 一条 grant。
- 顶部按 `mode`、`status` 过滤；过滤在服务端执行，分页按 credential，不按 grant。
- owner 的零 grant 凭据放在「身份凭据」区域；非 owner 看不到。
- owner 的全部 grants 都展示，包括自己已不是该社区 Lord 的 grant；非 owner Lord 只展示本社区 grant，其他社区只通过 `unmanagedGrantCount` 提示。
- 每条 grant 的编辑/撤销按钮由服务端返回的 `canUpdate` / `canRevoke` 控制；整卡撤销按钮由 `canRevokeCredential` 控制，不能只在 UI 用“已加载的 grants”推断。
- Dash 在收到列表时按本地时钟校准状态。已撤销优先；已到期的 ACTIVE 快照立即显示过期并收起 grant 操作、添加和轮换。过期时仅在 `isOwner` 和 `canRevokeCredential` 均为 true 时显示整卡撤销。重复收到同一快照不会触发额外请求；未来同批到期共用一次刷新。
- 新建时默认当前社区，可添加 `credentialCommunities` 返回的其他 Lord 社区；每个社区独立选择 `credentialGrantOptions(mode, community)` 返回的 action，勾选时按 `requires` 自动补齐依赖。
- MCP 允许 `grants: []`，表示仅身份摘要；单条 grant 的 permissions 也允许为空，表示能识别该社区但不能执行任何 action。两者都要在 UI 中明确说明。空 `grants` 没有社区可用于 Lord 校验，因此创建时仍要求调用者至少是一个社区的 Lord；身份凭据不绑定该社区。
- 手动凭据的明文 secret 只在创建成功时显示一次；轮换后的新 secret 同样只显示一次。

API token 页和 MCP 页可以继续保留两个入口、共用 grant 编辑组件；页面是否合并为一个 `mode` 过滤页，作为后续独立改动，不阻塞数据模型统一。

## GraphQL 契约

目标一次性改名，不保留 `apiToken` / `mcpAuthorization` 别名；旧字段随旧表删除。以下字段在实现前冻结，前后端按同一份 SDL 开发。

```graphql
enum CredentialType {
  API
  MCP
}

enum CredentialStatus {
  ACTIVE
  REVOKED
  EXPIRED
}

type CredentialActionOption {
  action: String!
  requires: [String!]!
}

type CredentialGrant {
  community: Community!
  permissions: Json!
  canUpdate: Boolean!
  canRevoke: Boolean!
}

type Credential {
  id: ID!
  userId: ID!
  isOwner: Boolean!
  issuer: User!
  mode: CredentialMode!
  name: String!
  type: CredentialType!
  prefix: String
  status: CredentialStatus!
  expiresAt: DateTime!
  revokedAt: DateTime
  lastUsedAt: DateTime
  grants: [CredentialGrant!]!
  canRevokeCredential: Boolean!
  canRotate: Boolean!
  canUpdate: Boolean!
  unmanagedGrantCount: Int!
}

type CredentialPage {
  entries: [Credential!]!
  totalCount: Int!
}

input CredentialGrantInput {
  community: String!
  permissions: Json!
}

type CreateCredentialPayload {
  credential: Credential!
  token: String!
}

type RotateCredentialPayload {
  credential: Credential!
  secret: String!
}

type Query {
  credentialCommunities: [Community!]!
  credentialGrantOptions(mode: CredentialMode!, community: String!): [CredentialActionOption!]!
  pagedCredentials(
    mode: CredentialMode
    community: String
    status: CredentialStatus
    pagi: OffsetPagiInput
  ): CredentialPage!
}

type Mutation {
  createCredential(
    mode: CredentialMode!
    name: String!
    expiresAt: DateTime!
    grants: [CredentialGrantInput!]!
  ): CreateCredentialPayload!

  addCredentialGrant(id: ID!, community: String!, permissions: Json!): Credential!
  updateCredentialGrant(id: ID!, community: String!, permissions: Json!): Credential!
  rotateCredential(id: ID!): RotateCredentialPayload!
  revokeCredentialGrant(id: ID!, community: String!): Credential!
  revokeCredential(id: ID!): Credential!
}
```

状态语义：

- `ACTIVE`：`revoked_at IS NULL AND expires_at > now()`。
- `REVOKED`：`revoked_at IS NOT NULL`，优先于 `EXPIRED`。
- `EXPIRED`：`revoked_at IS NULL AND expires_at <= now()`。
- `pagedCredentials` 的 `mode`、`community`、`status` 为 null 时不过滤；`community` 为空字符串按非法参数拒绝。
- `credentialCommunities` 返回调用者是 Lord 的社区；`credentialGrantOptions` 要求调用者是该社区 Lord。

错误语义沿用现有 GraphQL 错误形状，至少区分：

| 语义                                        | 触发条件                                                                |
| ------------------------------------------- | ----------------------------------------------------------------------- |
| `credential_not_found`                      | credential 不存在，或调用者无权知道它存在                               |
| `credential_forbidden`                      | 调用者不是 owner，也不是可管理该操作的社区 Lord                         |
| `credential_type_mismatch`                  | 用 API 凭据访问 MCP 入口，或反向                                        |
| `credential_grant_invalid`                  | 社区不是调用者 Lord、重复社区、permission 不是布尔值                    |
| `credential_action_not_allowed`             | action 未对该 mode 开放、grantable 为 false、调用者当前无权或依赖不完整 |
| `credential_unmanaged_grants`               | 非 owner 尝试撤销仍有不可管理 grant 的 credential                       |
| `credential_grant_not_found`                | 目标社区没有 grant，或 grant 已不存在                                   |
| `credential_grant_exists`                   | `addCredentialGrant` 的社区已有 grant                                   |
| `credential_not_active`                     | 对已撤销/已过期 credential 做 add/update/rotate/revokeGrant             |
| `credential_invalid`                        | name 为空/过长、expiresAt 不是未来、pagi/community 非法                 |
| `credential_expired` / `credential_revoked` | 认证时凭据状态无效                                                      |

## 迁移

不迁移历史 token。本次是一次性切换：旧 `api_tokens`/`mcp_authorizations` 只作为切换前快照，不写入新表；上线后用户需要重新签发。迁移不做双写、不做回填、不保留兼容读取。

### 执行步骤

1. 排空旧凭据的使用及管理请求，保存迁移前数据库备份，包含旧凭据表与账户、社区数据。
2. 执行 `CreateCredentials.up`。同一迁移建立新表、约束及索引，并删除存在的 `cms.api_tokens`、`account.api_tokens` 和 `account.mcp_authorizations`。执行后续索引迁移并核对最终结构。
3. 启用使用 Credential/Grant 的 API/MCP 认证、管理 GraphQL 与 Dash。分别在已开启的对应入口验证旧 secret 认证失败。
4. 重新签发 API 和 MCP 凭据，按类型、社区及 grant 验证允许和拒绝结果，再恢复流量。[本地演练记录](../migrations/evidence/mcp-credentials/2026-12-12.md)

### 回滚边界

- `up` 内完成建表、删旧表；`down` 直接报错，要求从备份恢复。它不提供在线回滚，也不承诺无损回滚。
- 用迁移前备份和旧应用版本才可恢复旧模型。本地演练已验证备份中的有效旧 API token 恢复后可以认证。
- 如果后续需要在线切换，必须另立迁移方案，不能把本实现说成可无损回滚。

## 对后续迭代和 API/MCP 的好处

### 后续迭代

- **接新渠道只加适配层。** 远程 MCP 已复用 MCP 类型。新增入口根据渠道和签发方式选择 `mode` 与 `type`，维护入口适配器及 operation allowlist；credential、grant、Passport、管理面和审计不需要再复制一套。
- **加新 action 不动凭据表。** 新能力进入 Catalog 和 grant 选项后，创建/编辑授权时自然出现；不需要给每个渠道加字段，也不需要改 Actor 或 Passport 的分支。
- **权限模型可以继续细化。** 从现在的社区级 action 扩展到资源级、字段级或时间窗时，变化集中在 grant 的 `permissions` 形状和 Passport 判定，不会扩散到每个渠道的凭据表。
- **生命周期操作可复用。** 轮换 secret、按社区撤销、按 action 收窄、过期和最后使用时间，都是一套 credential/grant 语义；新渠道直接继承。
- **测试面收敛。** credential/grant/Passport 的核心规则只测一次；渠道测试只需要覆盖入口认证、operation 合同和工具映射，减少“两个渠道各测一遍相同逻辑”。
- **管理面收敛。** 一个凭据列表、一个 grant 矩阵、一个撤销入口；新增渠道只是在列表里多一个 `type` 过滤，不需要新页面和新 API。
- **迁移成本只发生一次。** 旧 API token 和 MCP 授权迁到统一模型后，后续渠道不需要再做同类数据迁移；OAuth 仍需要自己的授权码流程，但 grant 可以直接复用。

### 对 API

- 一枚 API token 可以覆盖多个社区，多社区集成不再需要按社区签多枚 token、维护多套客户端配置。
- 可以按社区独立撤销或收窄权限，不必为了收回 A 社区而废掉整枚 token。
- 可以为同一用户签发不同用途的 token（只读分析、社区资料、身份摘要），每张卡是用户权限的不同子集。
- API token 的签发、列表、撤销、审计与 MCP 共用一套语义；管理页面和测试不再分叉。
- 未来接 OAuth 或第三方应用时，API 不需要再发明第三套凭据模型；OAuth 授权结果可以直接落成 credential + grants。

### 对 MCP

- 一枚 MCP 凭据可以访问多个社区；本地 Cursor/Claude 不需要为每个社区配置一个 server 或一枚 token。
- `tools/list` 可以按 credential 的 grant 并集过滤；工具执行时再按请求社区选 grant，和 API 的 Passport 语义一致。
- 远程 MCP、OAuth 接入、按社区限流和按工具审计都有统一的挂载点；不需要再维护一张 MCP 专属凭据表。
- MCP 管理面和 API 管理面共用 credential/grant；撤销、过期、签发人、最后使用时间的行为一致，减少“MCP 能撤、API 不能撤”这类漂移。
- 固定 operation 合同仍然保留：MCP 只能执行白名单查询，grant 只决定“能看哪个社区、哪些 action”，不会把 MCP 变成任意 GraphQL 代理。

### 对 API 与 MCP 共同

- **没有双模型漂移。** 认证、grant、Passport、撤销、审计只有一套实现；修一个渠道的权限 bug，另一个渠道同时生效。
- **渠道隔离仍然明确。** `type` 决定入口，API 凭据不能走 MCP，MCP 凭据不能走 API；统一的是模型和判定，不是凭据本身。
- **能力目录单一来源。** action、字段、工具和 grant 选项都从 Catalog/operation 合同推导，减少“文档有、代码没有”或“API 有、MCP 没有”的偏差。
- **客户端和 SDK 更容易复用。** 认证头、错误形状、撤销语义和审计字段一致，SDK/CLI/Agent 不需要为每个渠道写不同的凭据处理。

## 代价与新增限制

- **每次请求多一次 grant 读取。** 认证后要按 `credential_id + community` 取 grant；需要 `(credential_id, community_id)` 唯一索引，以及 `(community_id, credential_id)` 分页索引；必要时对热点 credential 做短缓存，并在撤销/修改 grant 时失效。
- **单枚凭据的影响面变大。** 一枚 token 可以覆盖多个社区，泄漏后的影响面比单社区 token 大。缓解手段是最小 grant、默认只开一个社区、按 grant 撤销、过期时间、审计和异常使用告警；不能只靠“token 很长”。
- **管理面更复杂。** 创建时要选多个社区和 action，列表要展示 grant 矩阵，撤销要区分整卡和单社区；UI 和校验都比单社区 token 复杂。
- **迁移是一次性断点。** 按本文决策不保留双模型；旧表、旧字段、旧 GraphQL 字段和旧 Dash 页面在切换时删除，旧 token 不迁移、全部失效，旧客户端必须重新签发并改用新字段。迁移窗口和回滚需要单独演练。
- **不解决所有问题。** 本文只统一凭据与 grant；OAuth 授权码流程、step-up/2FA、限流额度、用户角色模型、社区级 action 目录的缺口、远程 MCP 托管仍要单独设计。统一模型让这些能力有地方挂，不等于已经实现。
- **`type` 隔离是刻意的。** 同一枚 credential 不能同时用于 API 和 MCP；如果未来要跨渠道复用，需要显式设计，而不是靠去掉 `type` 检查。

## 安全边界

- token 明文只在创建时返回一次；数据库只存摘要和展示前缀。
- 撤销立即生效；不在应用层缓存 credential 或 grants，或确保缓存按撤销事件失效。
- `type` 与入口绑定，防止 API 凭据被拿到 MCP 入口复用。
- grant 不能大于用户当前权限；签发时校验，使用时再取交集。
- 零 grant 只用于身份摘要；空 permissions grant 只表示可识别社区但没有 action。不得把两者解释为“所有社区”。
- 零 grant 和 owner 的非 Lord credential 只能由 owner 管理；非 owner 的 Lord 不能凭 ID 撤销或轮换。
- 服务委托、浏览器 cookie、种子路径必须显式登记；不能因为缺少 credential 就落到普通用户分支。
- 管理操作按社区 Lord 限权；跨社区列表只返回调用者有权管理的社区。

## 验收

| 场景                 | 操作                                                              | 预期                                                                                                                                           |
| -------------------- | ----------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------- |
| 多社区读取           | credential 有 A、B 两个 grant，B 多一个 `community.read`          | A 分析成功；A 的 `community.read` 拒绝；B 的 `community.read` 成功                                                                             |
| 未授权社区           | 请求 C                                                            | 找不到 grant，拒绝，即使 owner 在 C 是 Lord                                                                                                    |
| 用户撤权             | 移除 owner 在 A 的分析权限                                        | A 分析拒绝；B 不受影响                                                                                                                         |
| 撤销单 grant         | 撤销 A 的 grant                                                   | A 拒绝；B 继续可用                                                                                                                             |
| 撤销 credential      | 撤销整枚凭据                                                      | A、B 及身份摘要全部拒绝                                                                                                                        |
| 渠道隔离             | 用 API credential 调 `/mcp/graphql`，反向再试                     | 两端都拒绝                                                                                                                                     |
| 零 grant 可见        | owner 创建 `grants: []` 的 credential                             | 列表出现「身份凭据」；`current_user` 成功；社区请求拒绝                                                                                        |
| 零 grant 越权        | 非 owner 的 Lord 拿到 id 调 `revokeCredential`                    | `credential_forbidden`，不能撤销                                                                                                               |
| 零 grant 撤销        | owner 撤销零 grant credential                                     | 成功；之后身份请求也失败                                                                                                                       |
| 身份摘要审计         | 零 grant credential 调 `current_user`                             | 成功；request event 的 credential_id 有值，community_id 为空，action=identity.read，reason=identity                                            |
| 无效 secret 审计     | 用错误 secret 调入口                                              | 拒绝；request event 的 credential_id/community_id/action 为空，reason=invalid_secret                                                           |
| 列表聚合全部 grants  | 非 owner Lord 只加载到 A，B grant 被隐藏                          | `canRevokeCredential=false`、`unmanagedGrantCount=1`，不能从可见 grants 推断                                                                   |
| 过期 owner 撤销      | owner 对 EXPIRED credential 调 revoke                             | 成功；`canRevokeCredential=true`；per-grant canRevoke 仍 false                                                                                 |
| 单 grant 硬删除      | 撤销 A grant 后再 add A                                           | 第一次删行；第二次可重新 add，不残留旧 grant                                                                                                   |
| 创建失败审计         | 创建时故意让某 grant 校验失败                                     | 整单回滚；独立事务留下 `credential.create_failed`，不产生半张 credential                                                                       |
| 并发写               | add/update/revokeGrant/revoke 与 rotate 并发                      | 同一 credential 串行；只有一个状态转换成功，审计与数据一致                                                                                     |
| 空 permissions grant | grant 存在但 `permissions: {}`                                    | 列表可见；所有社区 action 拒绝；grant 可单独撤销                                                                                               |
| owner 跨社区可见     | owner 已不是 B 的 Lord，credential 有 A、B grant                  | 列表显示 A、B；B 的 `canUpdate=false`、`canRevoke=true`；`unmanagedGrantCount=0`；整卡撤销可用                                                 |
| 非 owner 整卡撤销    | Lord A 看到 A+B credential，B 不可管理                            | `canRevokeCredential=false`、`unmanagedGrantCount=1`；整卡按钮不出现，可撤销 A                                                                 |
| 增加 grant           | owner 在 B 仍是 Lord，对已有 credential 调用 `addCredentialGrant` | 原 token 立即读 B；不生成新 token；重复社区返回 `credential_grant_exists`                                                                      |
| 审计事件             | 创建两条 grant、修改一条、整卡撤销                                | 创建有 2 条 `grant.create` + 1 条 `credential.create`；修改有 before/after；整卡撤销有 1 条 `credential.revoke` + 每条 grant 的 `grant.revoke` |
| 请求审计             | allow 和 deny 各一次                                              | `credential_access_events` 各一条，含 request ID、命中的 grant/空、community、action、result                                                   |
| 创建边界             | 重复社区、非法 action、缺依赖、name 为空、expiresAt 过去          | 整单回滚，不留半张 credential；返回对应错误码                                                                                                  |
| 修改边界             | 非 owner；owner 已非 Lord；已撤销/过期 credential                 | 均拒绝；权限与状态错误可区分                                                                                                                   |
| 增加边界             | 非 owner；非 Lord；重复社区；已撤销/过期 credential               | 均拒绝，原 grant 不变                                                                                                                          |
| 轮换并发             | 两个 `rotateCredential` 并发                                      | 只有一个成功；旧 secret 失效，新 secret 唯一，grants 不变                                                                                      |
| 状态优先级           | 同时 revoked 和 expired                                           | 归 `REVOKED`；分页跨页稳定，`totalCount` 正确                                                                                                  |
| 分页过滤             | type/status/community 组合过滤                                    | 服务端过滤；`EXISTS` 不产生重复 credential；不依赖前端当前页                                                                                   |
| `last_used_at`       | 5 分钟内并发请求                                                  | 数据库条件更新最多写一次；写失败不影响 allow/deny                                                                                              |
| 迁移切换             | 建新表、切代码、删旧表                                            | 旧 token 不迁移，down 只能从备份恢复；不承诺无损回滚                                                                                           |
| 迁移正式             | 迁移前签发的 API/MCP 凭据                                         | 新结构、旧 API 失效、重签及备份恢复已在本地验证。MCP 按统一凭据模型验收                                                                        |

测试落点：

- Passport 单测：多 grant、无 grant、用户撤权、依赖不完整、空 permissions。
- 认证单测：类型隔离、过期、撤销、摘要匹配、`last_used_at` 条件更新、request event。
- 管理 API 测试：零 grant 可见/撤销、owner 跨社区可见但不可改、`canRevokeCredential`、`unmanagedGrantCount`、列表按全部 grants 聚合、`canUpdate`/`canRevoke`、过期 owner 撤销、status 分页、add/update/rotate、type 候选、跨社区分页、审计 before/after、创建失败独立事务、错误码。
- Dash 测试：零 grant 身份卡片、owner 全部 grants、非 owner 隐藏 grant、per-grant 按钮、整卡按钮、状态服务端过滤、默认当前社区。
- 入口集成测试：`/graphql` 与 `/mcp/graphql` 的多社区请求。
- 迁移测试：新表约束、旧表删除、旧 token 认证失败、`down` 拒绝回滚。

现有回归入口：[统一凭据测试](../../backend/api/test/groupher_server_web/credentials_test.exs)、[公开合同测试](../../backend/api/test/groupher_server_web/schema/public_contract_test.exs)。

## 实施顺序

1. 数据模型与迁移：`credentials`、`credential_grants`；旧 token 不迁移，旧表直接删除。
2. 认证与 Passport：统一 credential 解析，`Actor` 持有 credential + grants，`token_permits?` 按 scope 找 grant。
3. 管理 API 与 Dash：保留现有第三方入口，改成跨社区凭据列表；多 grant 创建、增加、修改、轮换、单 grant/整卡撤销、状态分页和审计；API/MCP 共用 grant 编辑组件。
4. 切换与清理：API/MCP 入口切新表，删除旧字段、旧查询和旧表。
5. OAuth 已通过独立 type 接入，复用 grant/Passport。

## 未决问题

- API token 页和 MCP 页是否最终合并为一个 `mode` 过滤页，还是保留两个入口共用 grant 编辑组件；当前按后者设计，不阻塞数据模型。
- `issuer_id` 是否允许 Lord 为其他用户代发；当前仍限制签发人等于所有者。
- 是否为 grant 增加单独的限流/配额；当前仍按渠道限流，grant 只表达权限。
- `credential_management_audits` 的保留期和归档策略；表结构已冻结，保留期未定。

MCP 请求经过 [Phoenix 源站共享额度](../mcp/authorization.md#源站共享额度)，计数表独立于凭据和审计生命周期。
