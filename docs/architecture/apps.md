# Groupher Apps

> 状态：架构约定
>
> 更新：2026-10-30

## 背景

Groupher 的 Phoenix 后端继续保持模块化大单体，现有 Context 仍然拥有领域数据、
权限和事务。这里的“拆子应用”不是把 Phoenix Context 拆成一组拥有独立数据库的
微服务，而是把适合其他运行时、独立部署或独立扩缩容的执行逻辑移出 Dashboard
和 Phoenix。

拆分主要解决以下问题：

- 隔离内容解析、媒体处理、AI SDK、第三方平台 SDK 等重依赖。
- 缩小 Dashboard 的服务端构建范围和部署耦合。
- 让长任务、外部网络调用和第三方投递拥有独立的超时、重试与扩缩容策略。
- 允许 Node、Python 和 vendor application 使用各自最合适的运行时。
- 把第三方平台故障限制在对应执行边界内。

除 `Apply` 和系统级的 `Auth` 外，业务 UI 仍然留在 Dashboard。逻辑迁出
Dashboard 并不必然缩小浏览器端 bundle；它主要移走服务端依赖、构建负担和部署
耦合。`Apply` 隔离低频的社区创建流程，`Auth` 统一所有前端应用的登录和会话入口。

## 总体原则

### Phoenix 保持领域所有权

Phoenix Context 继续负责：

- 用户、社区和权限。
- 社区配置及各类业务数据的 source of truth。
- 配额、计费、审计和人工操作记录。
- 最终业务校验和数据库事务。

子应用不得直接连接 Phoenix 数据库。需要领域数据时，使用有界、可审计的内部 API
或由 Phoenix 发布的版本化事件/快照。

### Dashboard 保持产品 UI

除 `Apply` 和 `Auth` 外，导入、资源管理、AI、风控、分析和集成配置页面都留在
Dashboard。`Integrations` 只是 Dashboard 中的功能分组，不是服务端子应用。

### 子应用拥有执行逻辑

子应用可以拥有以下非领域状态：

- 临时文件和不可变任务产物。
- 队列、重试状态和投递记录。
- 外部服务的短期缓存或只读快照。
- 运行时指标、trace 和诊断信息。

这些状态不能替代 Phoenix 中的业务记录。

### 统一接入和服务信任

- 面向用户的 URL 尽量由 Gateway 保持稳定，再转发到不同部署。
- 内部调用使用 service-to-service 身份、短期凭证和明确的 community/user scope。
- 写操作必须支持幂等键；异步流程应携带 correlation ID 和 trace ID。
- 子应用返回结构化诊断，不能把第三方错误或敏感信息直接暴露给用户。
- 长任务优先使用队列、Workflow 或 Phoenix Outbox，避免请求链无限延长。

### 服务身份与用户委托

Auth 的 `/oauth2/token` 为注册服务签发有 audience 和 scope 的短期凭证。代表用户调用时，服务身份与用户授权分别传递，Phoenix 校验后绑定到 delegated actor，再执行领域准入。新增调用应从已有消费者确认所需资源、操作和凭证。[服务身份合同](../auth/service-delegation.md) · [Content Publisher 调用](content-publisher.md#93-delegated-user)

## 本地开发

子应用的本地域名、HTTPS、Gateway 入口和端口映射约定见
[`Portless 本地子应用域名`](../infra/portless.md)。Portless 只负责本地寻址和生产域名
形态模拟，不替代 Dev Hub 的进程管理，也不改变各子应用的部署边界。
服务间 endpoint 的命名和注入约定见 [`子应用地址配置`](../infra/service-endpoints.md)。

## 子应用清单

| 子应用                                                     | 运行形态                                | UI 所在位置            | 定位                               | 当前状态                                 |
| ---------------------------------------------------------- | --------------------------------------- | ---------------------- | ---------------------------------- | ---------------------------------------- |
| [`import`](../import)                                      | Cloudflare Workers + Workflows + R2     | Dashboard              | 多来源内容导入和标准化             | 已独立承载 server implementation         |
| [`converter`](../converter)                                | Cloudflare Worker + AnyDoc WASM         | 无独立 UI              | 单文件到 Markdown 的格式转换       | 已有独立服务                             |
| [`assets-hub`](../assets-hub)                              | Node/Hono                               | Dashboard              | 上传、校验、读取与对象清理         | 分阶段推进                               |
| [`apply`](../apply)                                        | 独立 TanStack Start 前端                | 独立 UI                | 社区申请与创建流程                 | 申请与审核流程已实现                     |
| [`auth`](../auth)                                          | Cloudflare Worker / 本地 Node + Auth.js | 独立系统 UI            | OAuth、登录和统一会话入口          | 生产经 Edge Router 接入                  |
| [`gateway`](../gateway)                                    | Node/Hono                               | 无独立 UI              | 稳定入口、反向代理和服务路由       | 本地 Dev Gateway，生产入口见 Edge Router |
| [`Press`](../press)                                        | Cloudflare Workers / Hono               | Dashboard 配置         | 单向、缓存友好的官方内容输出       | 生产已硬切 Worker；Fly 已退役            |
| [审核 AI Worker](../../backend/review-ai-worker/README.md) | Cloudflare Workers AI                   | ReviewBot              | 文本审核请求和意见映射             | 仓库已有实现                             |
| [`posthouse`](../posthouse)                                | Node/Hono                               | Dashboard Integrations | Webhook、IM 和邮件的收发中心       | 规划中                                   |
| [`ai`](../ai)                                              | Node/Hono                               | Dashboard、Docs 和 IM  | AI 能力编排和 provider 适配        | 规划中                                   |
| [`co-edit`](../ideas/collaborative-editing.md)             | 独立同步服务（POC 选 Node）             | Dashboard / Community  | 富文本实时同步、在线光标和连接管理 | POC 方案，未实施                         |
| [`risk-center`](../risk-center)                            | Node/Hono                               | Dashboard              | 风险信号查询、聚合和低延迟判定     | 规划中                                   |
| [`umami`](../umami)                                        | 自托管 vendor application               | Dashboard              | 社区访问统计                       | Fly.io；Neon `umami-dev`                 |

## 运维服务

| 服务                                 | 运行形态                      | 职责                                                  | 当前状态                                      |
| ------------------------------------ | ----------------------------- | ----------------------------------------------------- | --------------------------------------------- |
| [Status](../../ops/status/README.md) | Cloudflare Worker + Cron + D1 | 仅检查 Edge Router 和五个前端 Worker；D1 保存当前状态 | 生产运行；不探测 Phoenix、GraphQL 或 Fly 后端 |

Status 是生产运维服务，不属于产品子应用，也不是本地开发进程。它通过 Cloudflare Service Bindings 检查前端 Worker，不会启动被监控服务。

跨应用的 TanStack rewrite 基线、方案和评审统一放在 [`rewrite/`](../migrations/tanstack)，不与
Dashboard 自身的版本迁移合同混放。

## 总体关系

```mermaid
flowchart LR
  User["用户与社区访客"]
  Dashboard["Dashboard"]
  Apply["Apply"]
  Auth["Auth"]
  Gateway["Gateway"]
  Phoenix["Phoenix modular monolith"]
  Apps["Node 子应用"]
  Converter["converter"]
  Umami["Umami"]
  Status["Status Worker"]
  StatusD1["Status D1: current state"]
  StatusCron["Cloudflare Cron Trigger"]
  FrontendWorkers["edge-router / landing / community / dash / apply / inspire-me"]
  Providers["外部平台、AI、邮件、IM 与对象存储"]

  User --> Gateway
  Gateway --> Dashboard
  Gateway --> Apply
  Gateway --> Auth
  Gateway --> Phoenix
  Gateway --> Apps

  Dashboard --> Phoenix
  Dashboard --> Apps
  Apply --> Phoenix
  Auth <--> Phoenix

  Phoenix <--> Apps
  Apps --> Converter
  Apps <--> Providers
  User --> Umami
  Dashboard --> Umami
  User --> Status
  StatusCron -->|every 2 minutes| Status
  Status <--> StatusD1
  Status -->|Service Bindings: frontend only| FrontendWorkers
```

图中的双向连接只代表受信任的 API 或事件交换，不代表共享数据库。Status 的箭头代表健康探测和当前状态读写，不代表业务请求或后端唤醒。

## 不再单独拆分的概念

- `Content Writers`：不创建。文章、Docs、Changelog 等写入继续由现有 Phoenix
  Context 负责。
- `Chat Bots`：平台连接和消息传输归入 `posthouse`；回答生成和工具调用归入
  `ai` 或 Phoenix。
- `Webhooks`：归入 `posthouse` 的 inbound/outbound transport。
- `Integrations`：只保留为 Dashboard 的产品导航和配置集合。
- `Content Convert`：使用独立 `converter` Worker。
- `Blackhole`：继续作为 Phoenix Context；对应的 Node 执行应用命名为
  `risk-center`。

## 推荐实施顺序

1. Import 已独立部署为 `import` Worker，Dashboard 保留 UI 与用户代理。
2. Converter 已使用 `converter` Worker，本地 workerd 与线上入口一致。
3. 建立 `assets-hub`，先统一上传、删除、公共 URL 和容量结算链路。
4. 建立 `posthouse`，从 outbound webhook 和 Phoenix Outbox 开始。
5. 建立 `risk-center` 的最小查询接口和 Phoenix `Blackhole` 规则快照。
6. 建立统一的 `ai` 应用，再按实际运行差异决定是否细拆。
7. 在独立 `Apply` 前建立统一的 `auth` 边界；按产品需求推进 `Press` 和
   Umami 部署。

实施顺序不是调用依赖顺序。每个子应用都应以可独立部署、可回滚且不改变 Phoenix
领域边界的最小切片开始。
