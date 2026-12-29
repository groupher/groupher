# Groupher Dev Hub

> Dev Hub 本地存储路径正在调整，本文中的旧路径及文件名可能已失效。当前实现状态和目标路径见 [Dev Hub 本地存储整理](../../docs/architecture/dev-hub-storage-reorganization.md)。

Groupher Dev Hub 是 Groupher monorepo 的本地开发控制台。它把分散在不同目录、端口和终端里的前后端服务集中到一个界面中，负责启动与停止进程、展示日志、识别端口占用、观察运行指标，并把 Git 状态、配置文件和服务依赖关系放在同一处。

![Groupher Dev Hub 服务列表](./docs/dev-hub-overview.png)

## Scenarios 本地历史

从页头进入 Scenarios，查看当前 checkout 的默认输出 `.playwright/scenarios/runs/<计划前缀>-<时间戳>` 或直接导入的 `.playwright/scenarios/<运行目录>`。只读接口 `GET /api/scenarios` 复用 Hub 访问校验，[报告读取器](./src/server/scenario-reports.ts)核对计划摘要、候选版本、执行键和验收步骤。将托管产物的 `plan.json`、`summary.json` 和 `system` 目录复制到同一新目录即可浏览。浏览无需启动业务服务或连接业务库。

Overview 按执行键计数，并预览原计划的执行范围。Cases 按业务 ID 筛选，Runs 查看尝试号、分片耗时、来源和未完成步骤。缺失、错版或含外部链接的报告计入不可用数。接口只返回展示字段，隐藏原始诊断、凭据和受管实例标识。

通过状态要求计划、样本摘要、运行身份、必要步骤和清理结果一致。原始汇总与分片冲突时拒绝展示。摘要校验用于识别内容不一致，导入时仍须确认产物来源。运行 [报告回归](./src/server/scenario-reports.test.ts) 验证共享键、错版、空样本伪通过和链接拒绝。

受管 secondary Hub 的 [场景控制接口](./src/server/scenario-control-routes.ts)接受同源请求和当前 `x-groupher-instance-id`。先向 `/api/scenarios/control/preview` 提交 `{"ids":["业务 ID"]}`，再用返回的 ID 调用 `POST /api/scenarios/control/<ID>/start`。用 `GET /api/scenarios/control/<ID>` 查看结果，向同一 ID 的 `/cancel` 发送 POST 请求取消。预览一分钟内可使用一次。仅允许完整、版本固定的本地 System 合同，同时最多运行一批。GitHub 专用合同保留在托管工作流。

在 Scenarios 展开「运行本机 System 场景」，预览后确认启动。运行中可见已结算分片数，可取消并查看回收结果。取消会停止已登记的进程组并尝试回收本轮 Seed。清理未确认时保留原报告和回收记录，按[场景指南](../../docs/infra/tooling/acceptance/scenarios.md)处理。

`post.publish` 提供本机 System 合同，使用 Seed 正式发布入口，随后由独立访客回读公开列表。它要求本 checkout 的、已登记且可通过证书校验的 secondary full Hub。点赞往返仍为 GitHub 专用。

图中是列表视图：顶部汇总当前分支、代码改动和服务数量；中间按 Frontend / Backend 分组展示服务及技术栈；每个可运行服务都可以直接启动，运行后还能展开终端、查看指标或重启进程。右上角可以在列表视图和依赖关系图之间切换。

## 为什么需要 Dev Hub

Groupher 不是单进程项目。日常开发可能同时涉及 Community、Workspace、Landing、Dev Gateway、Phoenix、文档转换器以及本地研究工具。只靠多个终端手动管理会带来几个反复出现的问题：

- 每个服务的目录、启动命令、端口和环境变量都不同。
- 很难快速判断端口对应的是 Dev Hub 管理的进程，还是外部已经启动的进程。
- 日志散落在不同终端，停止开发时容易残留子进程。
- 前端路由、GraphQL API 和其他服务之间的依赖关系不直观。
- Git 改动、服务配置和 CPU / 内存状态需要在多个工具之间来回查看。

## 启动服务的入口

调试项目服务时，使用 Hub CLI 或对应的 Make/package 公共 alias：

```bash
pnpm devhub status
pnpm devhub doctor --service workspace --json
pnpm devhub start workspace
pnpm devhub logs workspace
pnpm devhub url workspace
```

`doctor --service <id>` 在环境报告中增加该服务的必需和可选启动依赖及其当前状态；
依赖链来自服务的 `startPolicy`，与启动使用同一配置。Hub 不可验证或未运行时状态为
`unknown`，不推断服务已停止。状态仅是快照，不能替代登录、请求及业务操作的验收。
可选依赖的汇总分别列出已停止或不可用、正在启动或停止、状态未知的服务；`external`
进程的归属未经确认时也归入未知。
依赖配置取自当前 checkout，运行中的 Hub 可能尚未加载本次代码变更。
`--json` 供脚本使用；诊断不会启动服务或修改数据库。

需要查库时，使用 `pnpm devhub db inspect --target dev` 进入只读查询，或用
`pnpm devhub db inspect --target test --sql 'SELECT …'` 执行单条查询。目标核验、
临时角色回收及 SQL 限制见[多 worktree 数据库方案](../../docs/architecture/dev-hub-multi-worktree.md)。

根 `pnpm dev:*`、各应用的公开 `dev` 脚本和 Make public target 都转交 Dev Hub；Hub
内部通过 `:managed`/`.managed` 启动具体工具。不要绕过 Hub 直接运行 Vite、Phoenix、
`cf dev` 或临时端口命令。需要新增开发 listener 时，先在
`local/dev-hub/src/server/services.ts` 登记固定端口、依赖和 Portless alias，再添加公共
入口与静态清单测试。命名 E2E/parity runner 仅可保留其明确登记的隔离 listener。

这是一项仓库级入口约束，不能阻止同一台机器上的用户手工执行任意底层二进制。

Dev Hub 把这些知识固化为服务定义，并提供一个只监听 `127.0.0.1` 的统一入口。它不是生产运维面板，也不会替代各服务自己的开发命令；它解决的是本地多服务开发的编排和可观测性。

生产 [Status Worker](../../ops/status/README.md) 独立运行在 Cloudflare，负责前端入口可用性监控，不由 Dev Hub 启动、停止或管理。Dev Hub 中的 service status 反映本地服务进程和 readiness，不表示生产可用性。

## 三种运行方式

在仓库根目录运行：

| 命令           | 用途                          | 运行内容                                                                                            |
| -------------- | ----------------------------- | --------------------------------------------------------------------------------------------------- |
| `make dev.dev` | 开发 Dev Hub 本身             | 启动 Vite HMR 页面（`4310`）和独立 API（`4311`），修改 React、CSS 或 Node 代码时使用                |
| `make dev`     | 确保当前 checkout 的 Hub 运行 | 通过受管入口复用或启动 Hub；macOS 已安装桌面应用时，同时请求打开当前 checkout 的标签页              |
| `make dev.hub` | 前台运行当前 checkout 的 Hub  | 已有常驻实例时拒绝启动；Ctrl+C 只停止本命令启动的实例                                               |
| `make dev.app` | 构建并安装 macOS 应用         | 安装项目依赖、构建 production 页面和 Tauri `.app`、替换 `/Applications/Groupher Dev Hub.app` 并启动 |

### 推荐的日常开发流程

```bash
# 1. 开发 Dev Hub
make dev.dev

# 2. 开发完成后按 Ctrl+C 停止开发版

# 3. 重新构建、安装并打开桌面版
make dev.app
```

切换到 `make dev.app` 前必须先停止使用旧端口的 `make dev.dev`。桌面启动器通过当前 checkout 的受管 CLI 查找或启动 Hub，并核验返回的路径和本机地址；它不会接管 4310 上的旧实例。多 worktree 标签页的原生窗口验收仍待完成，详见[实施记录](../../docs/architecture/dev-hub-multi-worktree.md#第二阶段--一个桌面窗口每个-worktree-一个-tab)。

标签页和 checkout 参数转交需要重新构建并安装本版本桌面应用；已安装的旧版应用不会自动获得这些能力。Hub 或页面版本过旧时，对应标签页会显示诊断。

平时只使用 Dev Hub、不修改它时，直接从 Raycast、Spotlight 或 `/Applications` 打开 **Groupher Dev Hub** 即可，不需要先打开终端。

## 第一次安装

`make dev.app` 当前只支持 macOS。新环境需要先具备：

- Xcode Command Line Tools：`xcode-select --install`
- 当前 Node.js LTS
- pnpm，或 Node 安装中可用的 Corepack

然后在仓库根目录执行：

```bash
make dev.app
```

安装脚本会：

1. 检查 macOS、Xcode Command Line Tools 和 Node.js。
2. 在缺少 Rust 时下载官方 `rustup-init`，校验 SHA-256 后安装 stable toolchain。
3. 使用 `pnpm install --frozen-lockfile` 安装 monorepo 依赖。
4. 构建 production 页面，再构建并 ad-hoc 签名 `Groupher Dev Hub.app`。
5. 关闭已安装的旧版本，并安全替换 `/Applications` 中 bundle id 匹配的应用。
6. 刷新 Launch Services，然后启动新版本。

当前应用是本地开发工具，没有做 Apple notarization，不用于 Mac App Store 或对外分发。

Cargo 默认使用官方 `crates.io` registry。若当前网络访问官方源较慢，可以显式使用国内 RsProxy 镜像：

```bash
GROUPHER_CARGO_MIRROR=rsproxy make dev.app
```

也可以使用自动模式：脚本会先探测 RsProxy，不可用时使用官方源；RsProxy 构建失败时也会自动回退到官方源。

```bash
GROUPHER_CARGO_MIRROR=auto make dev.app
```

可选值为 `official`（默认）、`rsproxy` 和 `auto`。registry 选择只影响本次构建，不会修改 `Cargo.toml` 或 `Cargo.lock`。

## 能力

- **服务编排**：启动、停止和重启服务；按进程组清理子进程。
- **进程接管与安全边界**：启动时识别并重启可安全确认归属的旧服务；无法确认归属时保留为 `external`，避免误杀其他项目的进程。
- **实时状态**：通过 Server-Sent Events 推送服务状态、日志、Git 快照和指标。
- **内嵌终端**：使用 xterm.js 展示 stdout / stderr，并保留 ANSI 颜色。
- **列表与关系图**：既能按 Frontend / Backend 浏览，也能查看 Dev Gateway 路由和 GraphQL 依赖。
- **运行指标**：聚合服务进程组的 CPU、RSS 和进程数，也接收前端页面的 JS heap 与 long-task busy time。
- **Git 面板**：展示分支、staged / unstaged / untracked 汇总及 patch。
- **配置查看**：按服务读取 Next.js env、Elixir config 和 Python settings；敏感值只用于本地展示。
- **桌面唤起**：Tauri 单实例应用；关闭窗口时隐藏，从 Raycast、Spotlight 或 Dock 再次唤回。

## 架构

```mermaid
flowchart LR
  App["Groupher Dev Hub.app<br/>Tauri + Rust"] --> CLI["当前 checkout 的 pnpm devhub up"]
  CLI --> Registry["核验登记和实例身份"]
  Registry --> Server["当前 checkout 的受管 Hub<br/>本机独立地址"]
  Server --> UI["React UI"]

  UI <-- "REST + SSE" --> Server
  Server --> Manager["ServiceManager"]
  Manager --> Processes["受管进程组<br/>Community / Workspace / Phoenix / …"]
  Server --> Git["GitMonitor"]
  Server --> Config["ServiceConfigReader"]
  Server --> Metrics["MetricsStore + ProcessMetricsMonitor"]
```

桌面应用负责单实例、窗口生命周期和仓库定位；Hub 的发现、启动和身份核验由当前 checkout 的受管 CLI 完成。真正的服务编排逻辑仍在 Node 端，因此 Web 版本和 `.app` 使用同一套能力。首次启动完整 Hub 可能触发页面构建，已有实例则复用。

关闭红色窗口按钮只会隐藏窗口；退出桌面应用也不会停止 Hub 或它管理的服务。需要停止当前 checkout 的 Hub 时，显式执行 `pnpm devhub down`；该操作会停止该实例管理的服务，应先确认没有人正在使用。

### 运行状态与异常恢复

`pnpm devhub status` 会核对登记的 PID、进程启动时间和 `/api/identity`。
登记的 `running` 只是上次启动结果，当前状态以存活检查为准：

| 状态           | 含义与处理                                                               |
| -------------- | ------------------------------------------------------------------------ |
| `running`      | 进程及 API 身份一致，继续展示服务状态                                    |
| `starting`     | 启动预约仍有效，等待启动完成                                             |
| `stopped`      | 进程已退出且相关端口全部释放，可运行 `pnpm devhub up`                    |
| `orphaned`     | Hub 已退出，但 Hub、产品服务或历史端口仍在监听；输出服务与端口，保留登记 |
| `unresponsive` | 进程仍在，但启动超时或身份接口不可用；保留登记供检查                     |
| `conflict`     | PID 被复用、API 身份不一致或进程身份无法核验；不接管、不结束该进程       |

`status` 不回收登记或启动服务。`up` 只对确认退出且相关端口全部释放的实例执行恢复：
在登记锁内复核原实例、清理本实例拥有的别名，再释放旧运行记录并预约新实例。
清理失败时保留记录，不启动替代实例；工作区身份和数据库归属保持原样。
主环境核对固定产品端口，辅助环境核对预约的隔离端口。

正常通过 `down`、API shutdown 或退出信号关闭 Hub 时，会先停止受管服务、关闭 HTTP 监听，
再由当前实例核验自身身份并释放登记。强杀或断电无法执行退出清理，下一次 `up` 会重新检查并恢复。
实现入口为 [运行状态检查](src/server/hub-health.ts) 和 [生命周期控制](src/server/control-lifecycle.ts)，
隔离恢复测试见 [hub-recovery.test.ts](src/server/hub-recovery.test.ts)。

## 当前服务图

| 服务        | 默认端口 | 角色                  | 主要技术                              |
| ----------- | -------: | --------------------- | ------------------------------------- |
| Community   |   `3007` | 社区前台              | TanStack Start、React、TypeScript     |
| Workspace   |   `3005` | 社区管理后台          | TanStack Start、React、TypeScript     |
| Landing     |   `3002` | 官网与营销页面        | TanStack Start、React、TypeScript     |
| Dev Gateway |   `3003` | 本地域名与路由入口    | Hono、Node.js、TypeScript             |
| Inspire Me  |   `3010` | 本地反馈研究库        | TanStack Start、React、TypeScript     |
| Phoenix     |   `4001` | mock 模式 GraphQL API | Phoenix、Elixir、Absinthe、PostgreSQL |
| Converter   |   `8000` | 文档转 Markdown 服务  | Python、FastAPI、MarkItDown、Uvicorn  |

服务及关系的来源是 [`src/server/services.ts`](./src/server/services.ts)。新的服务应在这里声明工作目录、命令、端口、配置来源、技术栈和指标阈值；服务之间的路由或 API 依赖也在同一文件维护。

## Start Chain

Dev Hub 的启动行为由服务配置驱动，不从 Flow 里的路由/API 关系自动推断。Flow 关系描述运行时流量方向，例如 Dev Gateway 会路由到 Landing、Community 和 Auth；启动依赖描述“为了调试这个服务，哪些服务必须先可用”。

每个服务可以声明 `startPolicy`：

```ts
startPolicy: {
  defaultMode: 'self' | 'chain' | 'related'
  requiredDependencies: string[]
  optionalDependencies: string[]
}
```

启动模式含义：

- `self`：只启动当前服务。
- `chain`：启动强依赖，再启动当前服务。
- `related`：启动强依赖、弱依赖和当前服务。

没有声明 `startPolicy` 的服务默认等价于：

```ts
{
  defaultMode: 'self',
  requiredDependencies: [],
  optionalDependencies: [],
}
```

当前 `community` 和 `workspace` 默认使用 `chain`，Workspace 的必需依赖是 `dev-gateway`、`auth`、`phoenix` 和 `assets-hub`，可选依赖是 `import` 和 `converter`。因此点击主 `Start` 会启动默认链路，菜单里显示 `Start chain (default)`；需要隔离调试时，可以从小三角菜单选择 `Start only this service`；需要把 converter 一起拉起时，选择 `Start all related`。

### 进程接管、重启与日志

Dev Hub 的服务状态不仅由端口是否响应决定，还要区分进程是否能被安全识别和管理：

- 启动 Dev Hub 时，如果发现服务端口已经被占用，会检查监听 PID、进程组、工作目录和运行命令；对于能匹配服务定义的进程，Dev Hub 会先关闭旧进程组，再按 `startPolicy` 启动依赖和目标服务。
- 重新启动后的服务由 Dev Hub 自己 `spawn`，因此拥有新的 PID、进程组和 stdout / stderr 管道，日志会出现在服务卡片的终端中。
- `Start` 和 `Restart` 遇到可安全确认归属的旧进程时，也使用同一套“关闭旧进程后重新启动”流程，不会只把旧进程标记成 `running`。
- 无法确认进程归属时才显示 `external`。典型情况包括其他项目的 Vite/Node 服务占用同一端口、从不同目录手动启动的程序、代理或容器监听端口，或者进程命令与服务定义不匹配。此时 Dev Hub 不会关闭它，应该从原终端或所属工具停止。
- `external` 状态在能够读取监听 PID、进程组、工作目录和命令时可以点击。Drawer 会展示这些信息；只有 Dev Hub 能安全匹配服务进程组时，“Close matching process” 按钮才会启用。无法确认归属时仍展示诊断信息，但按钮保持禁用，避免误杀其他项目。
- 关闭旧进程后，如果端口没有在等待窗口内释放，Dev Hub 会停止重启流程并报告端口仍被占用，不会继续强行启动第二个实例。

因此，重新打开 Dev Hub 后看到旧服务被重新启动且有日志是正常目标；看到 `external` 则表示 Dev Hub 无法安全证明该进程属于当前服务。

Converter 和 Import 本地与线上使用同一份 Cloudflare Worker 入口，使用 `cf dev` 的 workerd、R2 和 Workflows 本地模拟，无需 Python 环境。

```sh
pnpm dev:converter  # http://127.0.0.1:8000
pnpm dev:import     # http://127.0.0.1:8001
```

Dev Hub 使用 `make be.converter.start` / `make be.import.start`，服务 ID 为 `converter` / `import`。本地域名为 `converter.groupher.localhost` / `import.groupher.localhost`；线上域名也统一为 `converter.groupher.com` / `import.groupher.com`。两个部署链接均指向 Cloudflare Workers。

`landing`、`gateway`、`inspire-me` 和当前后端服务没有声明强弱依赖时，只显示普通 `Start`，不显示小三角，也不显示依赖 Drawer 入口。

有依赖的服务在 Card Footer 会显示依赖图标。点击后打开 Drawer，按 `Required` 和 `Optional` 展示依赖列表。列表中的状态点来自当前 service status：

- 绿色：`running` 或 `external`。
- 黄色：`starting`。
- 红色：`stopped`、`stopping` 或 `error`。
- 灰色：`unavailable`。

## 技术栈

### Desktop

- Tauri 2
- Rust 2021
- `tauri-plugin-single-instance`
- macOS 原生 WebView 与窗口

### Client

- React 19 + TypeScript
- Vite 8 + Tailwind CSS 4
- React Flow + ELK.js：服务关系图与自动布局
- xterm.js：实时日志终端
- Recharts：指标趋势
- Pierre Diffs：Git patch 展示
- Base UI、Lucide、Motion

### Local server

- Node.js + TypeScript / TSX
- Hono + `@hono/node-server`
- REST API + Server-Sent Events
- Node `child_process` 进程组管理
- 本地 Git、配置与进程指标采集

## 目录

```text
local/dev-hub/
├── src/
│   ├── client/          # React 界面、视图、抽屉和浏览器端连接
│   ├── server/          # Hono API、进程、Git、配置和指标
│   └── shared/          # 前后端共享协议
├── src-tauri/
│   ├── src/main.rs      # 桌面启动器与窗口/进程生命周期
│   └── tauri.conf.json  # bundle 和初始窗口配置
├── scripts/
│   └── install-app.sh   # 一键构建、安装和启动 macOS 应用
├── docs/                # README 使用的项目图片
├── package.json
└── vite.config.ts
```

## 本地端口与数据

| 内容                          | 默认位置                                                |
| ----------------------------- | ------------------------------------------------------- |
| production Hub / 桌面应用后端 | `http://127.0.0.1:4310`                                 |
| `make dev.dev` Vite 页面      | `http://127.0.0.1:4310`                                 |
| `make dev.dev` API            | `http://127.0.0.1:4311`                                 |
| 指标数据                      | 用户数据目录下的 `Groupher/DevHub/<工作树标识>/metrics` |
| 桌面启动日志                  | Tauri 的应用日志目录中的 `launcher.log`                 |

Dev Hub 只监听 loopback 地址，不应改为局域网或公网服务。配置读取、Git patch 和进程控制接口都按“仅本机开发者可访问”的边界设计。

## 验证

```bash
# Node 端测试
pnpm --filter @groupher/local-dev-hub run test

# TypeScript
pnpm --filter @groupher/local-dev-hub run type-check

# 格式检查
pnpm --filter @groupher/local-dev-hub run format:check

# Rust 启动器
cargo test --manifest-path local/dev-hub/src-tauri/Cargo.toml --locked
```

## 集中本地配置

服务配置抽屉的 `<serviceId>.env` 页面支持查看配置来源、编辑允许的本地参数和重置覆盖值。配置保存在 Hub 私有的 `local/dev-hub/config/<serviceId>.env`；内部身份与密钥继续由 `service-identity.json` 管理。保存只影响该服务的下次启动，不自动重启或运行迁移。已有项目 `.env*` 仅作参考；外部凭据需要按服务白名单迁入面板。详见 [集中本地配置](../../docs/architecture/dev-hub-local-config.md)。

隔离浏览器验收：`pnpm --filter @groupher/local-dev-hub run test:environment-ui`，不接管当前 Hub 或应用服务。
