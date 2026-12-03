# Widget 首次真实接入 · Landing

**有条件通过，供批次 0 实施和验证。批次 2 以 0 和 1 的实际验收为前置。** 首版面向第三方网站，Landing 是第一个产品接入方。目标是管理员在 Dash 复制代码，访客点击宿主按钮后浏览社区公开内容。批次 0 先用外站和真实 Post 证明公共入口可用。当前运行时见[模块说明](../README.md)，原型记录见[历史设计](embedded-runtime.md)。

## 已确认的 GraphQL 路由合同

| 调用方                                                    | 目标入口                            | 服务端如何处理                                                                          |
| --------------------------------------------------------- | ----------------------------------- | --------------------------------------------------------------------------------------- |
| Groupher 自家网页（含 Landing 页面自身、Community、Dash） | `/graphql`                          | 读取浏览器会话，支持登录用户与匿名访客。Dash 管理安装使用管理员会话。                   |
| 客户的服务端集成                                          | `/api/graphql`                      | 验证社区 API token，按授予的权限和社区范围执行。                                        |
| 嵌入网站的 Widget（含 Landing 上的 Widget）               | `/api/graphql?widgetId=<public_id>` | 校验安装已启用、Origin 已登记，按匿名访客读取该社区允许展示的公开内容，无需 API token。 |

路由由发起请求的代码决定。验收 Landing 时，分别检查页面自身的 GraphQL 业务请求和嵌入脚本的取数请求。当前 checkout 仍把自家浏览器请求送往 `/api/graphql`；上表描述迁移目标。[入口迁移与验收](../../migrations/community-api-tokens.md)

### 请求策略矩阵

策略名与 Phoenix pipeline 为实施目标。Edge 和本地网关先解析精确路径及原始查询参数（保留重复项），再运行对应的 header 与 CSRF 策略。Phoenix 在 Endpoint 层独立按请求分类，直达上游也执行相同约束。

| 请求                                   | Edge header policy                  | Phoenix pipeline    | CSRF                | 身份               |
| -------------------------------------- | ----------------------------------- | ------------------- | ------------------- | ------------------ |
| /graphql（token 第四批启用）           | browser，保留会话 cookie            | :browser_graphql    | 沿用浏览器校验      | 会话或匿名         |
| /api/graphql 无 widgetId，迁移前       | 当前 graphql-browser-clean          | 当前浏览器 pipeline | 当前 Edge POST 校验 | 会话或匿名         |
| /api/graphql 无 widgetId，迁移后       | api-token，保留 Bearer，清除 cookie | :api_graphql        | 豁免                | 已验证 token actor |
| /api/graphql 出现 widgetId，两阶段相同 | widget-public，先检查混合凭据       | :widget_public      | 豁免                | 绑定安装的匿名访客 |

迁移前后两行描述一次切换。Widget 0–2 批只增加 widget-public；自家页面迁到 /graphql 和无 widgetId 分支的切换归 token 第四批。切换后只保留目标行为。

**分支优先级。** 精确命中 /api/graphql 且出现 widgetId 就进入 Widget 策略。空值、格式不符或重复参数返回 400。原始请求同时带 Authorization、Cookie 或服务委托凭据，一律在清理 header 前返回 400。客户端固定 credentials: omit。未知或停用安装拒绝读取，任何失败都终止在该分支。缺少 widgetId 才使用当期普通策略。

**CORS 归属。** Phoenix 持有安装来源配置，负责 OPTIONS 和转发至 Phoenix 的 POST 响应头。Edge 转发 Origin、预检方法和预检 header 名，透传响应头。Endpoint 通过互斥分支选择 Widget plug 或全局 Corsica。Widget OPTIONS 校验安装、精确来源、POST 与 Content-Type，通过后回复 204 并 halt；实际 POST 再验安装与来源，已允许来源的成功和业务错误响应均带精确 ACAO、Vary: Origin。Widget 的 OPTIONS 和 POST 都跳过全局 Corsica。跨域 ES module 及所有静态 import 的 ACAO 由 Landing 静态资源层提供，可对公开资源使用 *。

**Edge 提前拒绝。** 对单一、格式合法的 ID，Edge 生成 400 前通过受信上游复用 Phoenix 的安装与 Origin 判定（只传 ID 和 Origin）。确认安装启用且来源匹配时，Edge 为自己的错误响应写精确 ACAO 及 `Vary: Origin`；无法确认时只写 Vary，禁止原样回显任意 Origin。无效或重复 ID 无法定位唯一安装。Edge 与 Phoenix 共用判定合同与用例，Edge 不维护域名副本。

**判定调用合同。** Edge 只在对单一、格式合法的 ID 生成 400 前调用受信上游；请求只含 `widgetId` 和 `Origin`，不带浏览器 Cookie、Bearer 或委托凭据。Phoenix 只接受 Edge 的服务凭据，直连该入口的浏览器请求一律拒绝。0 批确定内部路径（建议 `POST /api/internal/widget/validate`）和服务凭据头；在路径和凭据确定前，Edge 不生成带 ACAO 的 400。调用超时建议不超过 150ms，具体值由 0 批实测确定；超时、非 2xx 或响应无法解析时按“无法确认”处理：只写 `Vary: Origin`，不写 ACAO，不缓存。成功判定可按 `(widgetId, Origin)` 短 TTL 缓存，但停用、轮换或修改来源必须在 Dash 保存后使缓存失效；0 批先不缓存，避免状态陈旧。

预检列出的是请求头名称。为使已登记外站能读到误带 Bearer 的实际 400，允许其 OPTIONS 声明 Content-Type、Authorization，随后在 POST 阶段一律拒绝混合凭据。0 批用浏览器 fetch（credentials: omit）断言可读 HTTP 400 和错误码，另用未登记来源验证没有 ACAO。Cookie 混用另验 HTTP 响应；协议保持 credentials: omit，客户端擅用 include 时浏览器仍可能屏蔽响应。

**请求体合同。** Widget POST 只接受单个 JSON 对象，例如 `{"operation":"WidgetBootstrap","variables":{}}`。Phoenix 将操作 ID 映射到版本控制中的固定 GraphQL 文档，调用同一 schema 下的 Widget 只读输出类型。批次 0 只需 Bootstrap 返回社区、可用视图和首屏 Post。完整合同增加 WidgetPostList、WidgetKanban、WidgetChangelog、WidgetDocTree，每个操作仅接受其声明的分页变量，社区由安装决定。拒绝未知操作、额外键（包括 query）、数组批量、越界分页和客户端社区参数。客户端无法提交 alias 或自选字段。输出仅取展示所需的 ID、标题、摘要、时间、链接或目录节点，不返回正文。普通 GraphQL 客户端继续使用各自入口的请求体合同。

**operation 版本与响应。** 发布后的 operation ID 永久对应同一份查询文档、变量定义、输出形状及字段语义。变更该合同另发 ID（例如 `WidgetBootstrapV2`）；先发布服务端登记项，再发布引用它的 runtime。已分发 runtime 可使用期间保留原登记项，构建检查比较已发布清单，阻止同名重定义。只维护登记文档，无请求格式适配层。

POST 统一使用标准 GraphQL JSON envelope：成功返回 `{"data":{…}}`，执行中部分字段出错可同时返回 data 与 errors；执行前拒绝返回 `{"errors":[{"message":"…","extensions":{"code":"…"}}]}` 并使用相应 HTTP 状态。Edge 与 Phoenix 的混合凭据错误统一为 HTTP 400 和 `WIDGET_MIXED_CREDENTIALS`。OPTIONS 成功为 204 空体。

## 0 · 公共入口 spike

| 边界       | 当前 checkout                                                                                                                                        | 拟实施与通过条件                                                                                                                                                                                                                                                                                               |
| ---------- | ---------------------------------------------------------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 脚本与模块 | 平台路由会把 `/widget/v1.js` 分给 slug 为 widget 的社区。Edge 已绑定 LANDING worker，Landing 自己有 assets 配置，Widget 构建产物尚未接入这条发布链。 | 建议把 Widget 构建的 loader 与可达 chunks 纳入 Landing 的静态发布目录。route-contract 在 slug 分支前精确识别 `/widget/v1.js` 和 `/widget/assets/*`，保留其他社区路径语义。用实际构建产物验证 MIME、跨域模块加载、缺失资源 404。先发布 hash 资源再更新可重新验证的 loader，旧 loader 所引用资源在缓存期内可读。 |
| GraphQL    | 当前 Edge 对浏览器 POST 执行 CSRF 检查并移除 Authorization。                                                                                         | 在这两步之前依据上表选择 widget-public；复用同一 schema 和公开内容读取。                                                                                                                                                                                                                                       |
| 浏览器跨域 | 全局 Corsica 位于 Router 之前，且生产来源正则的域名边界过宽。                                                                                        | 按上文采用 Phoenix 互斥分流，并修正平台来源正则，覆盖根域、合法子域和相似域名。                                                                                                                                                                                                                                |

[社区 API token 方案](../../migrations/community-api-tokens.md)规划后续把同一路径用于私密 Bearer 凭据。两项工作共用上表的路由合同，并在路由迁移时回归测试；Widget 开工依赖共享入口的匿名读取与跨域验收，可独立于用户 token 的签发、撤销和 Dash 管理批次。

实现入口见[共享路由](../../../packages/route-contract/src/index.ts)、[Edge 配置](../../../infra/edge-router/cloudflare.config.ts)、[Landing assets](../../../frontend/landing/cloudflare.config.ts)、[CSRF 校验](../../../infra/edge-router/src/index.ts)、[代理 header](../../../infra/edge-router/src/headers.ts) 和 [Phoenix Endpoint](../../../backend/api/lib/groupher_server_web/endpoint.ex)。

**通过证据。** 用已有数据的社区和可替换的安装 fixture，无需 Dash 或新面板。从受管测试页面的独立 HTTPS origin（例如已配置解析和证书的 customer.test，不属于 Groupher 白名单），经真实网关加载生产格式 loader 与 hash module，浏览器完成 OPTIONS → JSON POST，读到一条与社区公开页面一致的 Post。记录实际 URL、响应类型、允许来源和返回条目。换未登记来源应无法读取，停用后缓存过预检的浏览器也应读不到新数据。Landing 同源测试单独记录。客户 CSP 需放行静态脚本来源和 GraphQL 连接来源。此批是实施时的验证，本稿尚无通过记录。

**公开端点的成本上限。** 仅接受登记的只读操作与受限变量，由服务端选定查询文档，拒绝批量或任意文档。安装决定社区和可用视图，查询走公开 Gate 与发布可见性。建议每列表或列首批最多 5 项，目录限制深度和总节点数。接入前按单 IP、单安装限制频率并定义超额 429，在 spike 记录正常点击峰值、阈值及共享计数位置，测试超限和恢复。Origin 仅限制浏览器嵌入；即使调用方知道 ID，也只能读公开数据。

**0 批退出证据。** 除真实 Post 外，记录 module 及其 imports 的 ACAO、无效或重复 ID、ID 与 Bearer / Cookie 混用、停用、未登记来源、跨社区变量、含自选字段或 alias 的客户端文档、批量请求的结果。拒绝项均应在内容 resolver 之前结束。另验判定入口只接受服务凭据，超时或失败时只回 `Vary: Origin`，直连该入口被拒绝。正向用例用真实 widget_public 上下文执行未标 api.action 的 WidgetBootstrap，断言取得公开 Post；token 第四批用同一字段验证普通 API token 仍受 api.action 限制。

**共享计数位置（建议实施选型）。** 由 Phoenix 在现有 PostgreSQL 中使用共享固定窗口计数，独立于 CMS 发布节流。按命名空间、主体和窗口原子递增，过期窗口定期清理。Widget 使用可信来源 IP 和已验证安装的独立桶；社区 API token 使用独立的 token/IP 桶，复用计数实现。IP 限额先于安装查找，未知 ID 不创建安装桶。0 批在两个实例验证同窗合计上限、429 / Retry-After、窗口恢复，并记录实测写入延迟、热点和最终阈值；若实测不满足负载目标，在此批调整设施并同步 token 稿。

## 1 · 安装模型和 Dash

**public_id 格式。** CMS 以 16 个密码学随机字节生成无填充 base64url，前置 `w_`。对外格式为 `^w_[A-Za-z0-9_-]{22}$`，整串恰好 24 个 ASCII 字符。Edge、Phoenix 和 Dash 使用相同的正反例向量；Dash 原样复制服务端签发的 ID。

建议每社区一套安装。CMS 保存 community_id（唯一）、public_id（随机、唯一、明文）、enabled、allowed_origins 和常规时间戳。本地开发 origin 显式登记，避免将其带入生产。public_id 是可复制的安装定位符，浏览器按匿名访客执行读取，**整个读取流程无需 Bearer**。轮换原子替换 ID，旧代码立即失效。更新域名时保留 ID。停用可阻止后续读取；已经发送给浏览器的数据无法收回。

管理建议首版限社区 Lord，由后端按目标社区授权。安装记录保存 created_by、updated_by；创建、修改来源、轮换、停用与启用（含重新启用）在同一事务写入含操作者、社区、时间和变更项的审计事件。允许来源只接收精确 HTTPS origin，拒绝路径（根斜杠可规范化）、查询、片段、用户信息和通配符；规范化去重后建议最多 10 个。

当前 Dash 路由挂载旧 Drawer、CodeArea 和预览，包含 target_id、尺寸选项和占位 token。批次 1 替换 demo 的配置与复制合同，管理请求沿用当期 Dash 浏览器代理和管理员会话，可先于 token 第四批实施。浏览器入口迁移时随 Dash 一并切换。受权管理员通过管理 GraphQL 保存、刷新后复制同一代码、停用或轮换。轮换前说明所有嵌入点需要更新，成功后显示“请重新复制安装代码”。验证重复保存、跨社区权限和旧 ID 失效。[Dash 路由](../../../frontend/dash/src/routes/$community/widgets/index.tsx) · [旧配置](../../../frontend/core/unit/DsbThread/Widgets/Drawer.tsx) · [占位代码](../../../frontend/core/unit/DsbThread/Widgets/CodeArea.tsx)

## 2 · 第一条产品链路

```html
<button type="button" data-groupher-trigger>社区动态</button>
<script
  defer
  src="https://groupher.com/widget/v1.js"
  data-widget-id="w_AAECAwQFBgcICQoLDA0ODw"
  data-trigger="custom"
></script>
```

建议 v1 的真实安装只支持显式 custom 模式。使用宿主按钮，移除 demo 自带 launcher；生产 loader 和 Vite 开发 loader 同步读取新属性。单页一套安装，多个带标记的按钮切换同一面板；相同安装重复注入保持幂等，第二个不同安装报告配置冲突。委托监听支持 SPA 后插入的按钮，卸载时清理。首次点击在 document.body 下挂载一个 Shadow DOM 元素，记录触发元素，合并并发加载。失败可重试。关闭后焦点归还实际触发者。[loader](../../../frontend/widget/src/loader/index.ts) · [开发 loader 与构建](../../../frontend/widget/vite.config.ts)

Landing 页脚申请 CTA 旁增加次级按钮「社区动态」，使用 Dash 复制的安装代码。点击前只有 loader，首次点击下载 runtime 并发起一次首屏查询，返回社区标识、可用 tab 和首个可见 tab 的数据。默认优先 Post；关闭再开保留本实例已加载数据。此批用启用了 Post 的社区验收；再次从非 Groupher origin 完成同一路径，覆盖真实模块、预检、首屏及详情链接。[Landing 页脚](../../../frontend/landing/src/widgets/Landing/Footer/index.tsx)

## 3 · 内容、布局和操作

服务端返回“社区启用能力 ∩ Widget 支持视图”，按 Post、Kanban、Changelog、Doc 排序。关闭的能力隐藏，已启用但无公开条目才显示空态；全关闭时显示无可用内容。首次切 tab 按需加载，网络错误提供重试，切换安装或卸载时取消请求并丢弃迟到响应。技术栈沿用 Lit + 原生 fetch。

| Tab       | 查询来源及界面                                    | 详情与更多             |
| --------- | ------------------------------------------------- | ---------------------- |
| Post      | postPage，标题与摘要                              | 帖子详情、社区帖子列表 |
| Kanban    | ticketKanban，按公开列顺序纵向展示 ticket 卡片    | 工单详情、公开看板     |
| Changelog | changelogPage，按发布顺序显示日期与摘要           | 更新详情、更新列表     |
| Doc       | docPublicTree，保留发布目录的分组、顺序及链接节点 | 文档页、完整目录       |

建议 Widget 的 GraphQL 输出由服务端投影为条目 `url` 和视图 `viewAllUrl`（绝对 URL）。按社区 canonical origin 和公开路由生成；Ticket 卡片指向 ticket，关联来源才指向 post。社区已有 [Ticket 详情路由](../../../frontend/community/src/routes/$community/ticket/$id.tsx)，公开条目使用 ticket.innerId。Doc 区分目录、文档和显式链接，公开树本身已有 href；纯目录没有详情链接。用真实社区页面对照每类目标，避免拼出客户网站的相对地址。[Post](../../../frontend/core/schemas/pages/post.ts) · [公开 Kanban](../../../frontend/core/schemas/pages/ticket.ts) · [Changelog](../../../frontend/core/schemas/pages/changelog.ts) · [Doc 节点](../../../frontend/core/schemas/pages/doc.fragments.ts)

紧凑面板建议从现有 **384 × 600 CSS px** 开始，避免在未比对截图前改变已有尺寸；截图用于评审卡片比例、可见行数和底部导航。放大为项目窄 Drawer（475px，上下各 25px），同一面板切换尺寸，保留 tab 和滚动位置。桌面两种尺寸都建议采用有可访问名称的非模态 dialog，焦点进入面板，允许返回宿主操作。手机若占满可用视口则采用模态 dialog、aria-modal=true、焦点限制、背景 inert 与滚动锁，关闭或卸载恢复原状态。两种模式均支持 Esc 和焦点归还。tab 支持键盘切换与可读的选中态。[现有样式](../../../frontend/widget/src/styles.css) · [窄 Drawer](../../../frontend/core/ui/Drawer/salon/metrics.ts)

## 4 · 验收与包体积

| 批次             | 进入条件                                   | 完成证据                                                                                   |
| ---------------- | ------------------------------------------ | ------------------------------------------------------------------------------------------ |
| 0 公共入口       | 安装标识及策略矩阵确定，仅实施 Widget 分支 | 非 Groupher origin 的浏览器用真实模块读到公开 Post；未登记来源、停用与请求成本限制验证通过 |
| 1 安装配置       | public_id 模型确认，可与 0 并行设计        | Dash 保存、重开复制、更新来源、轮换、停用后重新启用、审计及权限测试                        |
| 2 第一条产品链路 | **0 和 1 均通过**                          | 从 Dash 到 Landing 点击显示真实 Post；独立 origin 重跑，点击前无 runtime，首次一次内容查询 |
| 3 完整浏览       | 2 通过，先测含四 tab 的生产原型            | 四类内容对照、禁用视图、空态、失败重试、键盘交互、移动端与放大还原                         |
| 4 最终验收       | 3 通过                                     | 构建尺寸与预算、同源及外站回归、有效详情链接、版本与验收记录                               |

当前 checkout 临时目录生产构建基线（gzip -9 等价压缩，逐个资源计数）：classic loader **1,312 B**，runtime **15,123 B**。样式经 `?inline` 进入 runtime JS，计入一次。建议预算：**点击前 ≤ 2 KiB gzip，首次点击新增可执行资源及样式合计 ≤ 22 KiB gzip**。首次业务 JSON 单独报告，首屏查询一次，图像独立列账。前后比较使用相同构建入口、压缩设置和 manifest 依赖闭包；多 chunk 时按实际加载去重。批次 3 展开前按同一口径测四 tab 原型，并分别记录首次切入其他 tab 的增量。超额先裁剪未使用字段和依赖、按需加载视图；仍超额时带测量值评审预算或范围，四个 tab 的交付范围由产品确认。阈值是待评审预算。[运行时](../../../frontend/widget/src/element/GroupherWidget.ts) · [构建检查](../../../frontend/widget/scripts/verify-build.mjs)

实施时跑 Widget 队列、runtime、构建、route-contract、Edge 和 Phoenix 公开查询的聚焦测试，再按上表做浏览器验收。反馈写入和登录身份留给后续需求。Widget 与社区 API token 共用 **/api/graphql**；自家网页走 `/graphql`。待评审实施项为**Landing worker 托管静态构建**和**两阶段预算**。
