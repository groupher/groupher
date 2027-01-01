# 本地 seed 命令

在目标 checkout 的仓库根目录运行。先准备并迁移该环境的开发库，启动本环境的 Dev Hub 和受管 Phoenix。服务端核对环境、实际数据库和调用者，通过业务入口创建资源。先用 `pnpm devhub doctor` 核对 checkout 和数据库归属。命令和可选参数以 `pnpm seed --help` 为准，查看帮助无需启动服务。

以下代码块可在同一个 Bash 或 Zsh 终端运行。「账号与社区」到「归档与清理」是一条连续的流程；「主题权限场景」和「常驻 home」可各自独立运行。每个新场景生成自己的 run 和 slug。重试未完成的操作时保留原变量、操作 key 和输入。run 记录资源归属，同一开发库中的 slug 仍须唯一。

加 `--json` 时，成功响应包含 `environment`（checkout 路径）、`run`、`command`、`status` 和 `result`。清理返回 `blocked` 或 `partial` 时以非零状态退出，错误以 JSON 输出到 stderr。

已有home社区的受控lord初始化统一使用 `pnpm seed user grant --run <run> --as <alias> --community home --role lord`。本地与CI均走私有 `/seed/graphql`，保留环境/数据库准入及synthetic run归属检查；不把普通Admin提升为lord，不与权限或其他scope混用。

## CI 场景测试

GitHub Actions 的全链路 job 使用同一套 `pnpm seed` 命令。job 设置 `GROUPHER_E2E_SEED=1`，在本机标准 PostgreSQL 端口创建 `groupher_e2e_<GITHUB_RUN_ID>`。Phoenix 在 dev 编译模式验证私有请求密钥、loopback 地址、实际 Repo 与数据库身份。seed 通过本次 job 的 Phoenix、Auth 和 Community 运行，home 准备跳过壁纸上传。运行示例与覆盖范围见 [E2E 指南](../../../../docs/e2e/README.md)。

## 账号与社区

创建两个合成账号并取得各自的会话 token。显式授予 owner 本例需要的全局建社区、申请归档权限。创建社区后，owner 持有初始 lord 关系。最后列出本 run 的账号和当前成员关系。

```sh
seed_run="demo-$(bun -p "require('node:crypto').randomBytes(5).toString('hex')")"
seed_slug="$seed_run"
pnpm seed user create --run "$seed_run" --alias owner
pnpm seed user create --run "$seed_run" --alias editor
owner_token=$(pnpm seed user login --run "$seed_run" --as owner --json | jq -er '.result.accessToken')
editor_token=$(pnpm seed user login --run "$seed_run" --as editor --json | jq -er '.result.accessToken')
pnpm seed user grant --run "$seed_run" --as owner --scope global --permissions community.create,community.request_destroy
GROUPHER_USER_TOKEN="$owner_token" pnpm seed community create --run "$seed_run" --owner owner --slug "$seed_slug" --title "Seed demo"
pnpm seed user list --run "$seed_run" --json
```

## 管理员邀请与权限

接上节。owner 邀请 editor，editor 用邀请的 key 接受。要验证产品内的接受流程，可以在 invite 后停下，通过 UI 接受。修改权限时传入完整权限集合；下面给 editor 增加 RSS 权限，再移除该成员。再次运行 user list 可以核对成员关系。

```sh
GROUPHER_USER_TOKEN="$owner_token" pnpm seed admin invite --run "$seed_run" --community "$seed_slug" --by owner --to editor --key invite-editor --permissions dashboard.theme.update
GROUPHER_USER_TOKEN="$editor_token" pnpm seed admin accept --run "$seed_run" --as editor --invite invite-editor
GROUPHER_USER_TOKEN="$owner_token" pnpm seed admin set-permissions --run "$seed_run" --community "$seed_slug" --by owner --member editor --key update-editor --permissions dashboard.theme.update,dashboard.rss.update
GROUPHER_USER_TOKEN="$owner_token" pnpm seed admin remove --run "$seed_run" --community "$seed_slug" --by owner --member editor --key remove-editor
pnpm seed user list --run "$seed_run" --json
```

## 创建文章

使用「账号与社区」中的 owner 和仍处于 active 状态的社区。启动本环境的 Phoenix、Auth 和 Community。脚本携带用户 token 向 Community 的 Content Publisher 提交 Markdown；Publisher 使用 SDK 中的文章 mutation。第一条创建未发布的 Post，第二条使用另一 key 创建已发布的 Post，按需运行。后续文章授权使用返回的 `articleId`。同一 key 重试须保持标题、Markdown 和发布方式一致。

```sh
GROUPHER_USER_TOKEN="$owner_token" pnpm seed article create --run "$seed_run" --as owner --community "$seed_slug" --thread post --key draft --title "Seed draft" --markdown "Draft body" --json
GROUPHER_USER_TOKEN="$owner_token" pnpm seed article create --run "$seed_run" --as owner --community "$seed_slug" --thread post --key published --title "Seed published post" --markdown "Published body" --publish --json
```

## 评论与回复

在目标 checkout 启动 Community 和 Phoenix。用两个已创建的测试用户各取一次 token。下面由 editor 发评论，owner 回复。每条发布命令携带该用户的 Bearer，Publisher 将 Markdown 转为 BodyBag 并代表该用户调用 Phoenix。账号和 token 须匹配。

```sh
editor_token=$(pnpm seed user login --run "$seed_run" --as editor --community "$seed_slug" --json | jq -er '.result.accessToken')
owner_token=$(pnpm seed user login --run "$seed_run" --as owner --community "$seed_slug" --json | jq -er '.result.accessToken')

# 替换成目标文章在社区中的数字 ID，支持 post、blog、changelog、doc
article_inner_id=1
comment_inner_id=$(GROUPHER_USER_TOKEN="$editor_token" pnpm seed comment create --run "$seed_run" --as editor --community "$seed_slug" --thread post --article "$article_inner_id" --key first-comment --markdown "This is a comment" --json | jq -er '.result.commentInnerId')
GROUPHER_USER_TOKEN="$owner_token" pnpm seed comment reply --run "$seed_run" --as owner --community "$seed_slug" --thread post --article "$article_inner_id" --parent "$comment_inner_id" --key first-reply --markdown "This is a reply" --json
```

同一账号和 key 的重试须保持目标、父评论和内容一致；成功返回 `commentInnerId`。清理 run 会在报告的 `comment_fixtures_retained` 中列出评论，内容与文章一样保留，不会删除评论。

## 归档与清理

由创建社区的 owner 请求归档，查看返回的 `lifecycle`。归档保留社区行、slug 和初始 lord。随后预览本 run 的清理范围，核对结果后执行最后一条。预览只读，apply 核对通过后封存 run，并逐项报告保留或受阻的资源。

```sh
GROUPHER_USER_TOKEN="$owner_token" pnpm seed community request-destroy --run "$seed_run" --by owner --slug "$seed_slug" --json
pnpm seed cleanup run --run "$seed_run" --json
pnpm seed cleanup run --run "$seed_run" --apply --json
```

## 典型测试 case

case 在 `dev/seed/cases/` 组合原子动作，准备可复现的初始状态；具体产品操作仍需在 UI 或真实入口验收。每个 case 使用新的 run 和社区 slug，重试同一 case 保持原参数。

### 主题编辑权限

该 case 创建 owner、editor、limited、一个新社区及已接受的管理员关系。用 editor 和 limited 在同一社区测试修改主题，前者具有 `dashboard.theme.update`，后者没有该权限。

```sh
theme_run="theme-$(bun -p "require('node:crypto').randomBytes(5).toString('hex')")"
pnpm seed case theme-edit-permission --run "$theme_run" --community "$theme_run" --json
pnpm seed user list --run "$theme_run" --json
```

`--roles owner` 仅准备 owner 和社区；`--roles owner,editor` 或 `--roles owner,limited` 只增加指定的管理员及已接受邀请。`--roles` 仅支持 `pnpm seed` 的 SDK 入口，旧 `pnpm devhub case` 入口会明确拒绝该参数。省略 `--roles` 仍准备完整的三个角色；参数必须以 owner 开头，不能重复或包含其他角色。每次重试保持同一角色集合。

浏览器 `users` fixture 默认仅准备 owner 和社区，member 按需创建。需要权限角色的场景在对应 `test.describe` 中用 `test.use({ seedRoles: ['editor'] })`（或 limited）声明。未声明的角色在打开上下文或登录前立即失败；每个用例仍使用独立 run、社区和浏览器上下文，每次登录仍走真实 Seed 登录入口。角色精简不共享用户、令牌或清理范围。

场景验收结束后，核对预览，再清理这个独立的 run。

```sh
pnpm seed cleanup run --run "$theme_run" --json
pnpm seed cleanup run --run "$theme_run" --apply --json
```

### 管理员邀请

准备待接受的邀请，适合测试邀请的产品界面；使用 `invitee` 登录后，在 UI 中接受。若只需要一个已经接受的管理员，换用第二条 case 命令；两种状态使用不同的 run。邀请授予 `dashboard.theme.update`，记录的邀请 key 为 `case-invitation`。待接受 case 在邀请已被决定后重跑会报告状态冲突。

```sh
invite_run="invite-$(bun -p "require('node:crypto').randomBytes(5).toString('hex')")"
pnpm seed case admin-invitation-pending --run "$invite_run" --community "$invite_run" --json

admin_run="admin-$(bun -p "require('node:crypto').randomBytes(5).toString('hex')")"
pnpm seed case admin-invitation-accepted --run "$admin_run" --community "$admin_run" --json
pnpm seed cleanup run --run "$invite_run" --json
pnpm seed cleanup run --run "$invite_run" --apply --json
pnpm seed cleanup run --run "$admin_run" --json
pnpm seed cleanup run --run "$admin_run" --apply --json
```

## 常驻 home

独立运行。为当前开发库准备常驻的 home 内容。先确认本环境的 Phoenix、Auth、Assets 已就绪，Assets 的上传完成回调可以到达 Phoenix。此动作固定使用 `home` run，无需传入上面示例的 run 或 slug。

```sh
pnpm seed home prepare --json
```

## 文章恢复与隔离测试

文章操作已经取得发送权但仍为 `pending` 时，清理和兼容命令 `cleanup close` 都会拒绝封存，直到该操作可以安全核对。尚未发送的 `prepared` 操作可随 run 封存而取消，之后不能再取得发送权。
已发送的待确认文章找不到可验证的已提交结果时，不会自动重发；发送前浏览器准备失败可重试。预览保留操作引用、准备时间和发送状态供排查。下游终态核对尚未实现，因此尚无法自动区分未提交与仍在执行。

执行 `pnpm test:seed-isolated` 可在临时 PostgreSQL 和独立的后端副本中运行 seed 并发、文章恢复、授权与环境准入测试，并验证 Mix 拒绝删除或重置模拟的主开发库与测试库；需要本机安装 PostgreSQL 工具及已安装的 Mix 依赖。命令结束后会停止并回收临时实例。它不替代受管服务与双 worktree 的端到端验收。

后端原子 seed 测试位于 `backend/api/dev/seed/__test__/`，case 测试位于 `backend/api/dev/seed/cases/__test__/`，已纳入普通 `mix test`；Dev Hub 的 seed 命令测试位于 `local/dev-hub/src/server/seed/` 下各自的 `__test__/`，可用 `pnpm --filter @groupher/local-dev-hub test:seed` 单独运行，也包含在 Dev Hub 的 `pnpm test` 中。

完整契约、权限与待完成的跨进程恢复见[本地 seed 设计](../../../../docs/architecture/local-seed-toolkit.md)。数据库登记、回收和双 worktree 验收见[多 worktree 方案](../../../../docs/architecture/dev-hub-multi-worktree.md)。

## Monitor V3 原型样本

在已经登记的 run 用户对目标社区具有 Lord 权限时执行：

```bash
pnpm seed case monitor-v3 --run monitor-v3 --as owner --community home --json
```

该私有操作仅在受托管开发库和 loopback seed 入口启用，不增加公共 GraphQL 字段。它创建 30 次真实凭据 Plug/Absinthe 三根字段请求（HTTP 200、一个根字段失败、三条准入决定、服务端生成长 Request ID），请求结束后立即撤销本次凭据；另外通过 Monitor 入口写入受控 Ticket 投影失败和 MCP 参数错误摘要。结果明确标记 `controlled-local-v1` 来源，不能当作生产流量或 Worker 真实传输的证明。

Logs/MCP Findings 使用真实检测规则和持久化路径，其受控采集覆盖由本地 fixture 显式声明；MCP 同一真实摘要同时生成社区与平台检测，用于保留平台处置能力的本地验收，不能作为生产采集健康证明。API 不注入覆盖函数、不强制扫描，必须等待真实 Cron 在两个相隔 300 秒且采集覆盖完整的窗口中确认。返回 `api_confirmation_earliest_until` 只是窗口最早下界，不代表发布已经成功；Collector 重启后还须等完整 900 秒覆盖建立。重复同一命令复用已保存样本和身份，不重复创建凭据或记录。三来源结果均由正常授权 GraphQL 供前端读取，不拦截网络或返回 mock 数据。记录遵守正常留存策略，run 的普通关闭流程撤销测试用户会话，受控监控历史保留供本地复查。
