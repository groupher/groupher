# Groupher 服务身份和用户委托 V2

> 状态：经过身份验证的服务到服务通信的目标合约。
>
> V2 与 Browser Auth 和 Session 中定义的生命周期是分开的
> [`browser-session.md`](browser-session.md)。 V1 回答用户是谁以及浏览器如何登录
> 继续。 V2回答哪个服务正在调用，它可能是哪个资源服务器
> 调用，它可以执行哪些操作，以及它是否代表用户。

## 实施状态

V2 应用程序代码迁移是跨 Auth、Phoenix 实现的，
Dashboard、Content Import、Assets Hub，按下，调度程序边缘：

- Auth 暴露 `POST /oauth2/token` 和 `GET /.well-known/jwks.json`。
- 初始客户端注册表受环境支持，存储 SHA-256 凭证
  哈希值，支持当前/下一个哈希值，并且仅授予注册的
  资源/受众/范围交叉点。
- 服务访问令牌使用 `RS256`、`typ=service_access+jwt`，10 分钟
  生命周期、精确受众、有限范围、`kid` 和 `jti`。
- `@groupher/service/auth` 提供内存单次飞行客户端和
  Node 资源服务器使用的有界 JWKS 验证器。
- Phoenix 在本地验证 Auth 服务 JWT，附加类型化的 `service_actor`，
  并在 GraphQL 中间件中强制执行准确的受众和操作范围。
- Auth -> Phoenix Browser Session 操作使用 Auth 自己的作用域服务
  身份。
- Dashboard -> Phoenix 和 Dashboard -> Content Import 使用 Dashboard 的作用域
  服务身份加上现有的用户访问凭证； Phoenix 绑定
  两个经过验证的参与者进入一个类型化的 `delegated_actor` 上下文。
- Content Import -> Phoenix 使用 Content Import 的范围服务标识并且
  仅转发委托操作的用户证明。
- Assets Hub -> Phoenix 回调和 Phoenix -> Assets Hub 删除使用
  特定于方向的范围服务标识。上传功能保留
  独立的域拥有的能力秘密，没有全局秘密后备。
- 按 -> Phoenix 公共投影读取迁移到范围服务
  代币。
- Phoenix -> 按缓存失效迁移到
  `sub=service:phoenix`、`aud=press:internal-api` 和
  `scope=press:cache:invalidate`; `PRESS_INTERNAL_TOKEN` 不再被使用
  应用程序代码。
- 调度程序 -> Dashboard -> Content Import 使用调度程序 - 和
  具有特定于工作范围的仪表板特定令牌。
- 生产 `server_trusted` 布尔值、全局 Trust Secret 中间件和
  端点特定的 Cron/Press 信任路径被删除。仅测试服务
  actor 适配器在 `allow_test_service_auth` 后面保持隔离并且不会
  不接受任何生产凭证或旧标头。

部署仍然需要配置每个环境的客户端注册表，
客户端凭据、签名 JWK 以及之前的 Assets Hub 能力密钥
迁移后的服务已上线。

## 相关文档

- [`docs/auth/browser-session.md`](browser-session.md) 定义 OAuth 登录、Browser 会话、访问
  续订、注销和设备/会话管理。
- [`docs/press/roadmap/original-delivery.md`](../press/roadmap/original-delivery.md) 记录当前公众新闻
  引导异常及其有界 Phoenix 投影。
- [`docs/assets-hub/roadmap/public-read.md`](../assets-hub/roadmap/public-read.md) 记录当前 Assets Hub
  信任和上传能力边界。
- [`docs/import/bulk-import.md`](../import/bulk-import.md) 记录
  当前的Dashboard、Content Import和Phoenix信任要求。
- [`docs/auth/oauth.md`](oauth.md) 涵盖 OAuth 的 MCP、特工、
  CLI 工具和第三方客户端。这些外部客户赠款不是
  服务身份。

## 问题

Groupher 目前有几种独立的机器身份验证机制：

```text
GROUPHER_SERVER_TRUST_SECRET
  shared by several first-party services calling Phoenix
  Phoenix reduces it to server_trusted: true | false

PRESS_INTERNAL_TOKEN
  used by Phoenix to call Press cache invalidation

CRON_SECRET and other endpoint-specific secrets
  used by scheduled or internal operations

x-groupher-client: press-v1
  identifies Press but is not a credential
```

全局服务器信任秘密仅证明请求知道一个共享的
值。它不证明哪个服务正在调用，也不表示
受众、操作范围、到期时间或每个客户端的撤销状态。每个持有者
具有相同的加密身份，因此一项受损的服务可以冒充
另一个和旋转秘密会影响每个持有者。与重用全局秘密相比，特定于端点的秘密减少了爆炸半径
秘密，但它们创建单独的轮换、审计、故障和部署
合同。 V2 用一个范围内的服务身份协议替换了这两种模式。

## 范围

V2涵盖：

- Auth拥有的服务客户端注册和凭证生命周期。
- 用于第一方服务的通用客户端凭证交换。
- 短暂的、受众限制的、范围限制的服务访问令牌。
- Auth 通过 JWKS 发布签名密钥。
- Phoenix 和其他资源服务器中的本地令牌验证。
- 按操作服务授权。
- 任一方向的服务到服务呼叫，而不仅仅是对 Phoenix 的呼叫。
- 用户委托的服务操作，需要服务和用户证明。
- 远离`GROUPHER_SERVER_TRUST_SECRET`迁移，
  `PRESS_INTERNAL_TOKEN`，以及等效的静态承载信任。
- 发布、验证、拒绝、轮换和撤销的可观察性，无需
  记录凭据。

V2 不取代：

- Browser OAuth 登录或 Browser Session 生命周期。
- Phoenix 护照、会员资格、所有权或商业授权。
- OAuth 为第三方客户端、MCP、代理或 CLI 工具提供资助。
- 短暂的域功能，例如单个有界资产上传。那些
  功能可以使用服务身份进行传输，同时保留其
  更窄的资源和目的限制。
- 网络控制、速率限制、请求验证或输出限制。

## 确认的决定

1. Auth 是唯一的服务令牌颁发者。
2. Phoenix 不添加特定于 Press 或每个子应用程序的令牌颁发端点。
3. Auth 公开一种通用的客户端凭证交换。
4. 每个服务和环境都有单独的客户端身份和凭证。
5. 服务访问令牌是短暂的 JWT，不使用刷新令牌。
   6、Token请求通过OAuth`resource`参数识别目标；
   发行的代币与确切的受众和有限的范围绑定。
6. 资源服务器在本地验证来自 JWKS 的 Auth 签名；他们不打电话
   Auth 对于每个请求。
7. 服务令牌证明调用服务，但不能替代用户或
   业务授权。
   9、用户委托的第一方操作带有标准化的双重证明
   请求：范围内的服务访问令牌加上现有的用户访问权限
   凭证。 Phoenix 验证两者并将它们绑定到一个类型中
   `delegated_actor`;任意的用户引用永远不会创建权限。
8. V2 涵盖子应用程序到Phoenix和子应用程序到子应用程序的调用。
9. 不允许使用全局管理员或通用 `server_trusted` 范围。
10. 完成的迁移删除了全局信任密钥和隔离静态密钥
    内部令牌，而不是将它们保留为永久后备。

## 身份模型

V2 区分了三个参与者：

```text
Browser user
  authenticated by Browser Auth V1
  authorized by Phoenix account, Passport, membership, and domain rules

Service actor
  authenticated by a V2 service access token
  authorized for a target audience and operation scopes

Delegated actor
  one service acting for one authenticated user
  constrained by both service scopes and the user's current permissions
```

身份不可互换：

```text
service identity != user identity
service scope    != Passport permission
network origin   != authenticated service
header name      != credential proof
```

## 目标架构

```text
                         +-------------------------+
                         |          Auth           |
                         | client registry         |
                         | credential verification |
                         | token issue             |
                         | signing keys + JWKS     |
                         +------------+------------+
                                      |
                         short-lived service JWT
                                      |
              +-----------------------+-----------------------+
              |                       |                       |
              v                       v                       v
          Phoenix                 Press                 Assets Hub
       verify locally          verify locally          verify locally
       check scopes            check scopes            check scopes
       business auth           route bounds            capability bounds
              ^                       ^                       ^
              |                       |                       |
              +---------- Content Import / other services ---+
```

Auth 位于令牌发布路径上，而不是位于每个受保护的请求路径上。资源
服务器缓存公共签名密钥并在本地验证令牌。

## 资源和受众登记

Auth 集中拥有来自外部请求的 OAuth 资源 URI 的映射
到内部 JWT 受众标识符。呼叫者请求注册的`resource`；
他们不会选择任意的 `aud` 值：

```text
https://api.groupher.com/press
  -> phoenix:press-api

other registered service resource URI
  -> exact resource-server audience
```

修复了不调用 OAuth 客户端凭证端点的第一方流程
仍然使用相同的受众注册表。 Browser Auth V1 因此发出
直接预注册`aud=phoenix:browser-api`；浏览器不提交
`resource` 参数。公共资源 URI 命名和内部受众命名
可能有所不同，但它们的映射是唯一的、环境范围内的，并且由 Auth 拥有。

## 服务客户端注册表

Auth 每个服务和环境拥有一条记录。逻辑模型包括：```text
client_ref
service_name
environment
status active | disabled
allowed_audiences
allowed_scopes
credential_version
credential_hash
next_credential_hash
created_at
rotated_at
disabled_at
metadata

````

要求：

- 生产凭证绝不会在开发或预览中重复使用。
- 不同的服务永远不会共享客户凭证。
- 生产、预览和开发使用隔离的 Auth 发行者和签名
  键集。资源服务器仅信任其自己环境的发行者/JWKS，并且
  受众配置。
- 相同的逻辑`sub=service:<name>`可能存在于多个环境中
  因为 JWT 主题与其发行者一起解释。如果环境
  如果共享一个发行人，客户主题和受众必须携带一个
  明确的环境身份。
- Auth 存储验证器/哈希值而不是可恢复的明文
  选定的客户端身份验证机制允许这样做。
- 旋转支持明确的当前/下一个重叠窗口。
- 禁用一个客户端可以防止新的令牌发布，而不会影响其他客户端。
- 允许的范围在服务器端注册；调用者无法获取作用域
  只需将其包含在请求中即可。
- 注册管理机构的运作是经过管理和审计的。

第一个实现可以使用客户端秘密。合同应允许
未来迁移到 `private_key_jwt`、工作负载身份或 mTLS，无需更改
资源服务器授权语义。

## 客户端凭证交换

Auth 公开一个通用端点。规范路线在期间是固定的
实现，但它遵循 OAuth 客户端凭证语义：

```http
POST <auth-service-token-endpoint>
Authorization: Basic <base64(client_id:client_secret)>
Content-Type: application/x-www-form-urlencoded

grant_type=client_credentials
resource=https%3A%2F%2Fapi.groupher.com%2Fpress
scope=press:article:read press:rss-feed:read press:site:read
````

第一个实现使用 `client_secret_basic`。 Auth 可能支持另一个
稍后注册了客户端身份验证方法，但请求仅使用一个
方法并且永远不会忽略客户端身份验证。

`resource` 遵循 RFC 8707，是标识目标 API 的绝对 URI。
Auth 在令牌端点明确支持此 OAuth 扩展参数
并将其映射到 JWT `aud` 值。不支持或不允许的资源是
拒绝`invalid_target`；它不会作为未知表单字段而被忽略。

响应示例：

```json
{
  "access_token": "<service-jwt>",
  "token_type": "Bearer",
  "expires_in": 600,
  "scope": "press:article:read press:rss-feed:read press:site:read"
}
```

授予的范围始终是请求的范围的子集
客户注册的许可名单。 Auth 永远不会添加未请求的范围。

确切的生命周期在实施之前就已确定；目标范围是
5-15 分钟。 Auth 强制执行最大值，资源服务器拒绝超出的令牌
那个最大值。

客户端凭据令牌不会收到刷新令牌。服务缓存
访问进程内存中的令牌并在到期前不久请求新令牌。
并发请求使用单次令牌获取。凭证值
切勿输入应用程序输出、浏览器代码、URL、日志、指标、缓存键，
或持久化的作业负载。

令牌端点适用：

- `client_secret_basic` 初始实施的客户端身份验证。
- 客户端状态和凭证版本验证。
- 资源到受众和范围许可名单。
- 速率限制和有界重试行为。
- `Cache-Control: no-store`。
- 没有凭证值的结构化审计事件。

## 服务访问令牌

JWT 受保护的标头包括：

```text
alg
kid
typ = service_access+jwt
```

最低索赔额：

```text
iss    Groupher Auth issuer
sub    service:<service-name>
aud    exact target resource server or API
scope  space-delimited bounded scopes
iat
nbf
exp
jti
```

可选声明必须有明确的验证者和授权使用。代币可以
不包含客户端机密、浏览器令牌、任意权限快照，或
敏感请求数据。

示例：

```text
protected header:
typ    service_access+jwt

claims:
iss    https://auth.groupher.com
sub    service:press
aud    phoenix:press-api
scope  press:article:read press:rss-feed:read press:site:read
```

对于此示例，Auth 映射请求的
`resource=https://api.groupher.com/press` 到内部受众标识符
`phoenix:press-api`。资源服务器验证映射的`aud`；来电者不
直接选择任意 JWT 受众。

为 Phoenix 颁发的访问令牌被媒体、Assets Hub、内容拒绝
进口等受众。具有 `press:article:read` 的令牌无法执行
印刷机配置突变或使印刷机缓存无效。

## 资源服务器验证

Phoenix、按、Assets Hub、Content Import，未来资源服务器共享
相同的验证合约：1. 从指定的服务器到服务器请求中解析承载凭证。2. 需要service-token类型；切勿将其与浏览器或外部混淆
API 访问令牌。3. 通过`kid`选择允许的Auth签名密钥。4. 验证签名和允许的算法。5. 验证 `iss`、精确 `aud`、`iat`、`nbf` 和 `exp` 以及有限的时钟偏差。6. 确认服务主体及所需经营范围。7. 将类型化服务参与者附加到请求上下文。8. 运行资源服务器业务和数据可见性检查。

JWKS 的缓存具有有限的生命周期。未知的 `kid` 可能会触发
拒绝前有速率限制的 JWKS 刷新。资源服务器无法关闭时
令牌无法验证；他们不会要求Auth反思每一个请求。

目标 Phoenix 上下文比当前布尔值更丰富：

```text
current
  server_trusted: true

target
  service_actor:
    subject: service:press
    audience: phoenix:press-api
    scopes:
      - press:article:read
    token_id: <jti>
```

操作中间件检查具体所需范围。没有兼容性
将任何有效服务令牌转换为不受限制的 `server_trusted` 的别名。

## 授权归属

Auth 拥有服务客户端的身份验证策略：

```text
client registration
credential verification and rotation
allowed audience/scope grant
service-token issue
signing keys and JWKS
client disable/revoke
token-issue audit and rate limits
```

资源服务器拥有对其操作和数据的授权：

```text
required operation scope
resource ownership and visibility
community and content bounds
mutation invariants
business rate/result-size limits
final 401 / 403 / 404 decision
```

Auth 发布 `press:article:read` 并不决定具体条款是否
公开。 Phoenix继续应用`CMS.Press`公共阶段，审计，存档，
线程、发布和结果限制规则。

## 纯服务运营

纯服务操作不代表用户。示例包括：

```text
Press -> Phoenix
  read bounded current public projections

Phoenix -> Press
  invalidate one community's Press cache

Phoenix -> Assets Hub
  delete a specific stored asset after Phoenix authorizes the lifecycle change

Scheduler -> Content Import
  sweep expired preview records
```

每个方向都使用调用者自己的身份和接收服务的身份
观众：

```text
Press -> Phoenix
  sub: service:press
  aud: phoenix:press-api
  scope: press:article:read

Phoenix -> Press
  sub: service:phoenix
  aud: press:internal-api
  scope: press:cache:invalidate
```

Phoenix 不得重复使用媒体的客户端凭据来呼叫媒体。来电者是
Phoenix，因此令牌主题必须是 `service:phoenix`。

## 用户委托的操作

某些工作流程需要服务证明和用户权限链：

```text
Dashboard -> Content Import -> Phoenix
Dashboard -> Assets Hub -> Phoenix
Dashboard Server -> Phoenix with a generated BodyBag
future private Press preview
```

仅服务令牌是不够的。它证明该请求来自
服务，但不能证明用户可以修改目标社区或
资源。

目标委托凭证绑定：

```text
user subject
service actor
target audience
allowed operation scopes
community/resource constraints where applicable
short expiry
unique token id
```

JWT 表示可以使用用户 `sub` 和 `act` 服务声明
演员：

```text
sub       user:<stable-user-subject>
act.sub   service:content-import
aud       phoenix:content-import-api
scope     docs:import:apply
resource_ref  community:<stable-community-subject>
```

`stable-user-subject` 是一个不可变的用户级标识符，定义为
账户。它不是登录名，也不是使用的 Browser Session `publicRef`
通过 V1 设备/会话 UI。委托的 `resource_ref` 约束使用
单独命名的稳定社区标识符；它不是 RFC 8707 令牌
请求 `resource`，并且这些引用不得折叠成一个通用的
`publicRef`概念。

Phoenix 然后需要满足以下所有条件：

1. 允许服务执行委托操作。
2. 用户身份是当前的并且允许执行操作。
3. 护照/会员资格允许具体行动。
4. 社区/资源与委托范围相匹配。
5. 目标状态和业务不变量仍然允许突变。

用户委托不能仅仅因为以下原因接受任意的 user-ref 标头
调用者有一个服务令牌。委托凭证仅在以下时间后生成：
用户和服务权限链已得到验证。

第一方委托使用一种狭义指定的双重证明传输：
服务令牌是 HTTP `Authorization` 凭证和现有用户
访问令牌仅在 `X-Groupher-User-Authorization` 中携带。资源
服务器在构造 `delegated_actor` 之前验证两个凭据；的
标头不能携带用户引用、会话引用或其他断言身份。这个
避免铸造和传播第二个派生凭证，同时保留
服务参与者和当前用户参与者之间显式的、可审计的绑定。
未来基于标准的令牌交换表示可能会取代这条线路
格式而不更改授权上下文或中间件合同。

## 当前到目标服务地图|来电者 |资源服务器|当前证明|目标证明|

| ---------------- | ------------------ | ------------------------------------------- | ---------------------------------------------------------------- |
| Auth | Phoenix |全球服务器信任秘密| `service:auth`，范围OAuth身份交换|
| Dashboard 服务器 | Phoenix |用户令牌加上全局信任秘密 |服务身份加用户委托|
| Dashboard 服务器 | Content Import |用户后端令牌加上全局信任密钥 | Dashboard 服务身份加用户委托|
| Content Import | Phoenix |用户令牌加上全局信任秘密 | Content Import 服务身份加用户委托|
| Assets Hub | Phoenix |全球信任秘密 |范围 Assets Hub 服务令牌 |
| Phoenix | Assets Hub |全球信任秘密 |范围 Phoenix 服务令牌 |
|新闻 | Phoenix |仅客户标记；没有凭证 |范围新闻服务令牌 |
| Phoenix |新闻 | `PRESS_INTERNAL_TOKEN` |范围 Phoenix 服务令牌 |
|调度程序|内部端点|端点特定的 Cron Secret |具有特定于作业范围的调度程序身份

本文档中的范围名称描述了所有权和意图。准确GraphQL
根据实施清单最终确定操作到范围的映射
迁移前。

## 按 Bootstrap 异常

直到 Press 迁移达到 V2：

- Press-to-Phoenix 读取仍然限于有限的当前公共预测。
- 他们不公开草稿、私人的、历史的、任意的修订/发布，或
  突变能力。
- `x-groupher-client: press-v1` 仍然是可观察性标记，不得
  视为身份验证。
- Phoenix-to-Press 失效保持其独立性
  `PRESS_INTERNAL_TOKEN`;它不得重复使用全局 Phoenix 信任密钥。
- 不得添加新的未经验证的新闻操作。

Press-to-Phoenix 是首选的第一个 V2 迁移，因为它是只读的，
已经有严格的公共投影范围，并行使代币发行，JWKS
验证、受众和操作范围，无需从委托开始
变异权威。

## 轮换和撤销

客户端凭证轮换：

```text
register next credential
  -> deploy caller with next credential
  -> observe successful token issue
  -> revoke previous credential
  -> confirm no previous-version use
```

签名密钥轮换：

```text
publish next public key in JWKS
  -> start issuing tokens with next kid
  -> retain previous public key through maximum token lifetime + clock skew
  -> remove previous key
```

禁用客户端会立即停止新的令牌发行。已经发行的代币可能
在短暂到期之前保持有效。每个令牌 `jti` 撤销是可选的
针对紧急或异常敏感的操作进行强化；它不能强迫
通过 Auth 的每个普通请求。

## 失败语义

```text
400
  malformed token request or unsupported grant

401
  missing, expired, revoked, or invalid service/delegation credential

403
  valid identity but wrong audience, service, scope, user authority, or
  operation permission

404
  resource absent or not visible to the fully authorized actor

409
  credential rotation or delegation-state conflict requiring reacquisition

429
  token issue or protected operation rate limited

5xx
  temporary Auth or resource-server failure
```

当 Auth 处于空闲状态时，调用者可以继续使用仍然有效的缓存服务令牌。
暂时无法使用。它无法绕过过期或铸造本地替代品。
令牌获取使用有界重试和单次协调。

## 安全要求

- 切勿向浏览器代码公开客户端凭据或服务/委托令牌。
- 切勿将浏览器 Cookies 转发为服务身份验证。
- 切勿跨服务或环境重复使用凭证。
- 当另一项服务是调用者时，切勿使用一项服务的凭据。
- 验证确切的受众，而不是接受整个平台的受众。
- 使用列入白名单的算法并拒绝未签名或算法混淆的令牌。
- 使用适当的缓存和传输规则保护令牌和 JWKS 端点。
- 在中间件和日志中将服务身份和用户授权分开。
- 保留有界 DTO、速率限制、幂等性和结果大小限制
  已添加身份验证。
- 不要将令牌、秘密、授权标头或完整的 JWT 有效负载放入
  应用程序日志、指标、跟踪、缓存键或错误响应。

## Observability

Record non-sensitive events for:

```text
client credential creation/rotation/disable
service-token issue success/failure
requested and granted audience/scopes
token validation failure category
unknown kid and JWKS refresh
scope and audience rejection
delegation issue and rejection
legacy Trust Secret usage during migration
correlation/request id
```

Logs may include stable service/client references and token `jti` where the
retention policy allows it. They must not include client credentials, token
values, browser credentials, or arbitrary user content.

## Migration Workstreams

Browser Auth V1 does not wait for this migration. If V1 ships first,
Auth-to-Phoenix sign-in/refresh/revoke operations retain the existing bootstrap
trust transport until their V2 edge migrates to `service:auth`. If
`service:auth` is ready first, V1 may consume it without changing the Browser
Session, Cookie, or one-time relogin contract. V2 migrates one service edge at a
time but does not keep the old Trust Secret as a permanent compatibility path.

### Workstream 1: Inventory And Contract

- Enumerate every current Trust Secret, internal token, Cron Secret, caller,
  receiver, operation, user dependency, and environment.
- Classify each edge as pure service or user delegated.
- Define resource-server audiences and operation scopes.
- Confirm which capability tokens remain separate bounded domain credentials.
- Freeze new consumers of the global Trust Secret.

### Workstream 2: Auth Issuer

- Add the service client registry and administrative lifecycle.
- Add the generic client-credentials token endpoint.
- Add short-lived service JWT issue with `kid` and JWKS publication.
- Add current/next credential and signing-key rotation.
- Add rate limits, audit events, and no-secret observability.

### Workstream 3: Shared Verification

- Add Phoenix service-actor context and operation-scope middleware.
- Add equivalent verifier support for Press, Assets Hub, Content Import, and
  future resource servers.
- Keep browser, external-client, service, and delegated token types distinct.
- Add unknown-`kid` refresh, clock-skew, audience, scope, and failure tests.

### Workstream 4: Pure Service Migration

- Migrate Press-to-Phoenix as the first contract proof.
- Migrate Phoenix-to-Press invalidation.
- Migrate Assets Hub and Phoenix callbacks in both directions.
- Migrate scheduled operations to scheduler/job-specific identities.

### Workstream 5: User Delegation

- Define the delegation-issue exchange and claims.
- Migrate Dashboard/Content Import/Phoenix flows.
- Migrate Dashboard/Assets Hub/Phoenix flows where user authority is required.
- Preserve Phoenix Passport and resource-state checks.
- Add confused-deputy, replay, cross-community, and stale-user tests.

### Workstream 6: Cutover And Removal

- Coordinate issuer, resource-server, and caller deployment.
- Revoke and remove `GROUPHER_SERVER_TRUST_SECRET` from every service.
- Revoke and remove `PRESS_INTERNAL_TOKEN` after Phoenix-to-Press migration.
- Remove fallback from domain capability secrets to the global Trust Secret.
- Remove obsolete `server_trusted: boolean` compatibility paths.
- Verify that no static secret silently grants platform-wide trusted-server
  authority.

The workstream order reduces security and operational risk; it is not a plan to
maintain two permanent protocols. Each migrated edge ends on the V2 contract.

## Deferred Hardening

- `private_key_jwt`, workload identity, or mTLS client authentication.
- Automated credential rotation orchestration.
- Emergency per-token `jti` revocation.
- Hardware-backed signing and client keys.
- Risk-based service-token TTLs.
- Full standards-based token exchange for external federation scenarios.

## Acceptance Criteria

- Auth is the only Groupher service-token issuer.
- One generic client-credentials exchange serves all registered first-party
  service clients.
- Every service and environment has a distinct client identity and credential.
- Production, preview, and development use isolated issuer/JWKS trust and
  audience configuration; tokens from one environment fail validation in
  another.
- Every service token has a short expiry, exact audience, bounded scopes, and
  identifiable service subject.
- Resource servers validate Auth JWTs locally through JWKS.
- Resource servers do not call Auth for every protected request.
- No generic administrator or unrestricted trusted-server scope exists.
- A valid service token does not bypass Phoenix Passport, ownership, visibility,
  state, or result-bound checks.
- User-delegated operations bind both the service actor and user actor.
- Delegated user subjects use an immutable user identity distinct from every
  Browser Session/device-list `publicRef`.
- Arbitrary user-ref headers cannot create delegation authority.
- Press cannot use its Phoenix token to call Press, Assets Hub, or another
  audience.
- Phoenix-to-Press invalidation identifies Phoenix as the caller.
- Browser Cookies and browser access tokens are not used as service identity.
- Client credentials and token values never enter browser code, URLs, logs,
  metrics, cache keys, or persisted job payloads.
- Client and signing-key rotation support bounded current/next overlap.
- Disabling one client does not disrupt unrelated services.
- `GROUPHER_SERVER_TRUST_SECRET`, `PRESS_INTERNAL_TOKEN`, and equivalent
  platform-wide static trust paths are removed after their callers migrate.
- No permanent boolean `server_trusted` compatibility path remains.## 参考文献

- OAuth 2.0 客户端凭据和客户端身份验证，RFC 6749：
  `https://www.rfc-editor.org/rfc/rfc6749#section-4.4`
- OAuth 2.0 资源指标，RFC 8707：
  `https://www.rfc-editor.org/rfc/rfc8707`
