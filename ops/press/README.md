# Press 上线验收工具

实施方案和已执行证据分别见 [迁移方案](../../docs/press/roadmap/workers-cutover.md) 与 [部署记录](../../docs/press/cloudflare-workers-deployment.md)。这些工具用于运维验收，不提供产品路由或备用运行时。

生产已切到 `press.groupher.com` Worker，旧 `groupher-press` Fly 应用已删除。保持 Free，超限拒绝服务、不升级；部署证据和 Search 独立遗留项见部署记录。生产由 `Deploy Press Worker` 工作流发布，Auth 统一使用 `auth.groupher.com`。

本地通过 Dev Hub 验证，发布后检查生产 Press 和 edge-router 的 `/health`、实际公开路由及 Free guard。运维验收见 [Press Workers 部署记录](../../docs/press/cloudflare-workers-deployment.md)。

## 公开路由验收

准备一个允许清除 Press 缓存的验收社区。fixture JSON 包含 `community` 和 `articles` 数组，每个元素填写 `thread` 与 `inner_id`。最终验收使用仓库外的 0600 签名配置，字段为 `clientId`、`clientSecret`、`tokenEndpoint` 和 `resource`，其中 resource 为 `https://press.groupher.com/internal`。

```sh
node ops/press/verify-public.mjs \
  --public-origin https://groupher.com \
  --internal-origin https://press.groupher.com \
  --fixtures /absolute/private-directory/fixtures.json \
  --auth-file /absolute/private-directory/invalidation-auth.json
```

公开输出暂停时加 `--disabled`，检查公开路由返回 no-store 503 和直连 Press 内容路径返回 404。

## 数据库只读探测

`backend/press` 的 `probe` mode 发布临时 `press-db-probe`，仅提供带随机 `PROBE_TOKEN` 的 `POST /internal/probe`。它执行只读 SQL 并等待 client 关闭，不读取业务内容、不写 cache/metrics。

```sh
PRESS_HYPERDRIVE_ID=<config-id> pnpm --filter @groupher/press exec cf deploy \
  --mode probe --secrets-file /absolute/private-directory/probe-secrets.json
```

通过受保护脚本发送 Bearer token，不将 token 展开到 shell 参数。核对匿名 401、指定 runtime role、UTC 和三个 analysis 表读取后删除临时 Worker：

```sh
cf workers delete press-db-probe --force
```

## 数据库 migration

`Deploy Press Worker` workflow 中 `apply_migrations=true` 启用独立 migration job。临时向目标 GitHub Environment 添加 `PRESS_MIGRATION_DATABASE_URL`；只有 migration job 可读取，deploy/Worker 不接收它。migration 失败会阻断部署。记录 job 成功后移除该 secret；正常代码发布保持 `apply_migrations=false`。

production migration 和部署都要求 `confirm_press_cutover=true`，并遵循文档中的 best-effort 窗口顺序。

## Free 监控与 route 复核

生产保持 Workers Free：超限拒绝、不升级、不回退。Free 100k/day 是账号共享额度，UTC 零点重置；
Press 与 Auth、edge-router、其它 Worker 共用。5 MiB 的 61–75ms CPU 样本不符合标称 10ms，
大内容持续可用性未通过容量验收，不能因为低流量或一次 HTTP 200 宣称通过。

`Press Free guard` workflow 在 GitHub Actions 每 30 分钟（分钟 13/43）检查，执行端独立于
Workers。首次启用需要合并到仓库默认分支，并手动运行一次；GitHub Environment 使用现有
`press-production` 的 `CLOUDFLARE_API_TOKEN`，需要 Account Analytics Read 和本 zone 的
Workers Routes Read。权限不足、查询失败或探针异常均让 workflow 失败，不能当成零消耗。
GitHub 的 Actions 失败通知取决于接收者 notification/watch 设置；没有额外 webhook，也没有
自动升级/付款逻辑。配置代码已提供不代表定时任务已生效；部署记录须保留实际 run 链接。

```sh
bun test --timeout 120000 ops/press/free-guard.test.mjs
node ops/press/free-guard.mjs
# 每次修改 zone/route（包括重新部署 router/auth）后必须执行：
node ops/press/free-guard.mjs --routes-only
```

凭据通过受保护环境注入 `CLOUDFLARE_API_TOKEN`，不要把 token 放进命令参数、日志或聊天。
脚本只读 GET zone routes 并查询 Analytics GraphQL，不改变订阅、route、DNS 或内容。
复核要求 `groupher.com/*`、`www.groupher.com/*`、`auth.groupher.com/*` 的目标正确，且所有
指向 edge-router/auth 的本 zone routes 均显式 `request_limit_fail_open=false`。普通 curl 200
不能证明 fail mode 正确。新增其它 zone 时须把对应 zone/预期 routes 纳入脚本再发布。

告警阈值：UTC 当日全账号采样 invocation 估算 ≥70k；最近 30 分钟至少 100 次调用且错误率
≥1%；任一 CPU-limit rejection；或任一公开探针失败。报告包含账号调用/错误估算和拒绝样本，
不按单个 Press 请求简单乘算共享额度。Analytics 是 adaptive 采样且有延迟，invocation 与计费
request 口径不同，此阈值只是保守预警，不能保证耗尽前一定触发，也不能当作精确余额。
Hyperdrive SQL 额度与 Phoenix 回源专项告警仍待后续配置，本脚本不能替代它们。

公共探针检查 edge-router/Auth/Press health，以及同一个社区的 `llms.txt` 在主站返回 200、
在 Press origin 返回 no-store 404。在 GitHub Environment `press-production` 中设置
`PRESS_PROBE_COMMUNITY` 为启用了 `llms.txt` 的公开社区 slug。缺省使用 `home`。
探针失败直接告警，不依赖错误率的最小样本。平台拒绝可能发生在用户代码执行前，
必须结合外部探针与 Cloudflare Metrics 的 `exceededCpu`/1027 查看，不能只统计应用日志。
GitHub schedule 为 best-effort，可能延迟；半小时检查不构成可用性 SLA。

Press binding 抛出异常且 router 仍在执行时返回 no-store 503 + Retry-After；已有 HTTP 错误响应
保持原状态。账号额度耗尽导致 router 自身无法执行时接受 Cloudflare 1027/资源限制错误，
不保证由应用返回 503，绝不旁路到 origin。default 内容继续 404，health 不检查 DB/Gate 可用性。

Free guard daily 无维度 `sum` 与按 scriptName 分组总和已做同窗只读对照：483 = 483（10个分组）；不是 Dashboard 对账或精确账单。该证据及 Custom Domain 与 core routes 的复核边界见 [投递与统计说明](../../docs/press/effect-delivery.md#free-guard-的统计口径)。
