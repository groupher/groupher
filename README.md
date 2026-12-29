<img src="frontend/icons/logos/product/groupher.svg" width="80" height="80" alt="Groupher 标志" />

# Groupher

Groupher 帮助 SaaS 公司、开发者工具和开源项目建立自己的公开产品社区。成员在这里展示作品、分享经验、互相帮助，团队则能从真实讨论中发现问题，跟进工作并公开产品进展。

## 项目介绍

一位成员分享了部署方法，另一位补充了旧版本下的限制。后来者可以在 Community 找到这段讨论，向原作者追问，或补充自己的做法。即使团队没有创建工单，这段交流也能持续帮助新人。

发现共性问题后，团队可以在 Workspace 将帖子和评论关联到 Ticket，跟踪处理进度，维护官方文档和更新日志，再回到原讨论说明结果。团队也能管理社区品牌、成员权限、内容审核和数据分析。

[产品总览](docs/product/README.md) · [愿景](docs/product/vision.md) · [Community](docs/product/community.md) · [Workspace](docs/product/workspace.md) · [核心概念](docs/product/concepts.md)

## 适用客户

- SaaS 产品和开发者工具：建设帮助中心、反馈中心与公开路线图。
- 开源项目：沉淀文档、发布版本动态，并维护贡献者社区。
- 产品与客户成功团队：集中收集客户声音，公开处理进度，减少重复沟通。
- 专业服务和多产品组织：为不同业务建立独立社区，同时统一运营和认证能力。

## 核心能力

Groupher 由公开 Community、团队工作空间 Workspace、社区申请 Apply、统一认证 Auth 以及
内容发布、导入、媒体和格式转换服务组成。平台支持文章、Docs、Changelog、评论、互动、
成员与通知等完整内容链路，并通过 GraphQL API、Markdown、Feed 和 sitemap 服务网页与
其他系统消费。

## 子应用

每个已落地子应用的运行边界、本地命令和相关文档入口如下：

| 子应用           | 代码目录与 README                                                | 定位                               |
| ---------------- | ---------------------------------------------------------------- | ---------------------------------- |
| Landing          | [`frontend/landing`](frontend/landing)                           | 官网与产品信息站点                 |
| Community        | [`frontend/community`](frontend/community)                       | 面向访客的公开社区                 |
| Workspace        | [`frontend/workspace`](frontend/workspace)                       | 管理员与运营工作台                 |
| Apply            | [`frontend/apply`](frontend/apply)                               | 社区申请与创建流程                 |
| Icons Gallery    | [`frontend/icons/app`](frontend/icons/app)                       | 开发用图标目录与审计               |
| Widget           | [`frontend/widget`](frontend/widget)                             | 可嵌入的社区组件                   |
| Inspire Me       | [`frontend/inspire-me`](frontend/inspire-me)                     | 反馈平台研究工具                   |
| Auth             | [`backend/auth`](backend/auth)                                   | OAuth、登录与会话边界              |
| Phoenix API      | [`backend/api`](backend/api)                                     | 账户、CMS、权限与 GraphQL 领域后端 |
| Assets Hub       | [`backend/assets-hub`](backend/assets-hub)                       | 上传、对象访问与媒体执行层         |
| Import           | [`backend/import`](backend/import)                               | 外部内容导入与标准化               |
| Converter        | [`backend/converter`](backend/converter)                         | 单文档格式转换                     |
| Press            | [`backend/press`](backend/press)                                 | 官方内容的缓存友好输出             |
| Review AI Worker | [`backend/review-ai-worker`](backend/review-ai-worker/README.md) | 为 ReviewBot 执行文本审核          |
| Dev Gateway      | [`infra/dev-gateway`](infra/dev-gateway)                         | 本地开发入口与代理                 |
| Edge Router      | [`infra/edge-router`](infra/edge-router)                         | Cloudflare 生产边缘路由            |
| Status           | [`ops/status`](ops/status)                                       | 公共状态页与可用性监控             |

规划中的 `AI`、`Posthouse` 和 `Risk Center` 尚未作为独立代码应用落地，当前边界与实施
状态以 [`docs/ai`](docs/ai)、[`docs/posthouse`](docs/posthouse) 和
[`docs/risk-center`](docs/risk-center) 为准；完整应用划分见
[`docs/architecture/apps.md`](docs/architecture/apps.md)。

共享与开发支持组件也各自维护 README：[`frontend/core`](frontend/core)、
[`frontend/mock-server`](frontend/mock-server)、[`local/dev-hub`](local/dev-hub)、
[`packages/contracts`](packages/contracts)、[`packages/service`](packages/service)、
[`packages/route-contract`](packages/route-contract) 和
[`packages/publisher`](packages/publisher)。

## 技术与部署

前端采用 React、TypeScript、TanStack Start/Router、TanStack Query、GraphQL、Tailwind CSS
和 pnpm workspace；核心后端采用 Elixir、Phoenix、Absinthe、Ecto、Oban 与 PostgreSQL，
以模块化单体维护账户、CMS、权限和业务数据。Bun/Hono 承载 Gateway、Auth、Press 等
独立服务，Python/FastAPI 承载文档转换。生产环境使用 Cloudflare Workers 承载边缘应用，
Phoenix API 与 Press 通过 Docker 部署在 Fly.io；GitHub Actions 负责测试、类型检查、契约
校验和构建验证。

代码位于 `frontend/`、`backend/`、`packages/`、`infra/` 和 `ops/`，架构与部署说明见
[`docs/`](docs/) 和 [`docs/deploy/README.md`](docs/deploy/README.md)。
