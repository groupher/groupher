# 浏览器场景测试

> 状态：current

从仓库根目录运行。Playwright 用 Chromium 操作 Community 和 Workspace；涉及持久化的断言要用刷新或另一个用户的独立浏览器会话读取结果。

## 本地 setup

先安装仓库指定的 Node、pnpm、Elixir/OTP 和 PostgreSQL 扩展，再运行 `pnpm install --frozen-lockfile` 和 `pnpm exec playwright install chromium`。使用当前 checkout 自己的 Dev Hub、数据库和 HTTPS 地址。secondary 的首次登记、两个数据库和 hosts 初始化见[多 worktree 环境](../architecture/dev-hub-multi-worktree.md)。本机 hosts 初始化需要交互终端。

已准备的环境使用下面的入口。首次在空开发库运行访客场景时，先启动 Assets 和 Phoenix，通过 seed 准备 home 的公开帖子与更新日志。home prepare 会配置常驻 home，请在专用开发库执行。

```sh
pnpm devhub up
pnpm devhub doctor
pnpm devhub start assets-hub
pnpm devhub start community
pnpm seed home prepare --json
pnpm test:e2e --list
pnpm test:e2e scenarios/workspace/appearance.live.spec.ts --ui
pnpm test:e2e --project=fullstack
```

运行真实场景时 fixture 通过当前 checkout 的 Hub 启动 Community 和 Workspace 的依赖链，获取各自的 canonical URL。写设置的测试创建自己的社区。测试结束后服务继续供开发使用。HTML 报告位于 `.playwright/scenarios/report/`，失败时包含页面截图和错误上下文。

## 目录与工具链

`frontend/e2e/scenarios/` 下按产品分为 community、workspace、auth、landing。Community 按 post、changelog、kanban 等功能细分。跨应用场景放在发起操作的目录。角色写在测试标题里。例如主题测试在 Workspace 选择并保存配色，访客刷新 Community 后读取实际 CSS 颜色。

| 场景                                           | 根目录命令                | 环境                                                                        |
| ---------------------------------------------- | ------------------------- | --------------------------------------------------------------------------- |
| 跨应用业务场景                                 | `pnpm test:e2e`           | 匹配 `*.live.spec.ts`，真实 Phoenix 和数据库                                |
| Workspace overview、wallpaper SSR、ticket 发布 | `pnpm test:e2e:workspace` | Workspace 与 mock GraphQL                                                   |
| 访客页面 SSR、分页与 cursor                    | `pnpm test:ssr:community` | Community SSR 与 mock GraphQL                                               |
| 桌面分页、移动端滚动、展开回复                 | `pnpm test:e2e:community` | 原有 Phoenix 分页专用数据集，见 `backend/api/scripts/seed_pagi_browser.exs` |
| 注册、OAuth 回调、会话与撤销                   | `pnpm test:e2e:auth`      | Auth、Workspace、Community、受控 OAuth provider 和 mock API                 |
| Landing smoke                                  | `pnpm test:e2e:landing`   | Landing 原有 smoke 环境                                                     |

后五个入口沿用原来的专用监听器以及 primary checkout 限制。对应 spec 与真实服务 spec 可以同目录运行和维护，由两份配置明确选取。查看单个 suite 的清单时可在该命令后加 `--list`。

## Seed 与多用户

本地 `fixtures/users.ts` 用现有 `theme-edit-permission` case 创建独立社区，包括 owner、能改主题的 editor 和已加入管理组但缺少该授权的 limited。每个身份使用独立 BrowserContext，匿名读取使用 Playwright 的默认空会话。业务测试从已建立的真实会话开始，OAuth 本身由 Auth 套件验证。

通过的场景自动清理，失败的本地场景会保留现场。报告的 `seed run` 标注给出对应的 run。用 `pnpm seed user list --run <run> --json` 核对成员。预览 `pnpm seed cleanup run --run <run> --json` 后加 `--apply` 执行。清理策略会保留部分内容与审计记录。详见 [seed 命令](../../backend/api/dev/seed/README.md)。访问 token 仅供测试进程使用。

## 各角色的场景

| 操作者                 | 操作                                                                     | 验证结果                                                             |
| ---------------------- | ------------------------------------------------------------------------ | -------------------------------------------------------------------- |
| 访客                   | 浏览 home 的 Post、Changelog、Kanban、Doc 和 About                       | 帖子预览和详情正文一致，更新日志可重新打开，看板、FAQ 和社区简介可读 |
| 发帖人和另一名登录用户 | 发布帖子、评论和回复                                                     | 访客可展开同一条评论，读取两层对话                                   |
| 普通用户               | 从简洁帖子列表或零票帖详情点赞，再撤销                                   | 独立访客刷新后依次读到 1 票和 0 票                                   |
| 评论读者               | 添加和撤销感谢表情                                                       | 另一浏览器刷新后能看到计数变化                                       |
| 主题管理员             | 在 Workspace 保存 Solarized                                              | 刷新 Workspace 后选中状态保留，匿名 Community 页面使用对应颜色       |
| 无主题授权的管理员     | 尝试保存同一设置                                                         | 后端返回权限错误，owner 刷新后看到原设置                             |
| 社区 owner             | 取消外观预览，通过 Workspace 的同源 GraphQL 接口保存社区简介和 OG 站点名 | 取消后原主题保留，另一管理员读到新简介，访客页面的 OG 元数据更新     |

看板用例在 Workspace 取消一次别名编辑，通过同源 GraphQL 接口保存列名，再由独立访客打开该社区的 Kanban 核对结果。

## 场景边界

发帖、评论、楼中楼回复使用用户浏览器的同源 Publisher 接口，再由其他会话从页面查找标题、正文和回复关系。当前发帖主按钮未绑定提交，评论编辑器是占位组件，故这几条不计作编辑器 UI 覆盖。投票和表情的添加、撤销及访客回读使用真实页面控件。互动测试通过 owner 的真实设置接口填入本社区的 About 地址。空官网社区另有真实场景，覆盖访客 SSR 首屏和会员从 About 导航到帖子。历史故障见[新社区主页问题](../issues/new-community-post-list-homepage.md)。

详情点赞场景从零票开始，验证首次点赞后正文可读、重新加载后能撤销，以及独立访客读到两次计数变化。历史故障见[帖子详情点赞问题](../issues/post-detail-first-upvote.md)。

Basic info 的默认路由没有子标签，当前保存逻辑在该路径提前返回。SEO 的保存分支尚未接通，别名保存时读取的列表也没有合并正在编辑的值。这三项覆盖真实 Workspace API 写入和独立浏览器读取。主题保存、撤销和权限拒绝均通过 Workspace 界面验证。

## GitHub Actions

[Full-stack scenarios](../../.github/workflows/e2e-scenarios.yml) 使用 job 专属 PostgreSQL、迁移和实际的 Phoenix、Auth、Community、Workspace 进程。CI 的一次性数据库由 job 销毁。CI 和本地共用 pnpm seed 命令与 GraphQL 文档。CI 在服务启动后准备 home 内容，省略需要 Assets Hub 的壁纸上传；写操作同时检查 job 的显式开关、loopback 连接与实际数据库名称。UI 断言与本地共用。
