# Dev Hub 本地操作

这里的 `.gql` 文件供 `local/dev-hub` 的 `pnpm seed` 使用。它们让 Dev Hub 能通过 HTTP 请求当前 checkout 的 Phoenix，完成普通业务 API 不负责的本地准备工作，例如创建测试用户、给测试用户签发会话 token，以及登记和清理某次测试创建的资源。

`dev` 表示这些操作只属于本地开发流程。调用需要 Dev Hub 管理凭据，并且 Phoenix 会核对 loopback 请求、受管开发环境和开发数据库。它们不属于普通 API 或未来 MCP/Agent 使用的业务操作。普通业务请求放在 `backend/api/sdk/gql/` 的 `community/`、`admin/`、`article/`、`comment/` 和 `user/` 目录，使用用户 Bearer 或 Content Publisher。

## 文件用途

| 文件                                                                            | 用途                                         |
| ------------------------------------------------------------------------------- | -------------------------------------------- |
| `create_seed_user.gql`                                                          | 创建并登记一个本地测试用户                   |
| `login_seed_user.gql`                                                           | 为测试用户签发开发会话 token                 |
| `list_seed_users.gql`                                                           | 列出某个 run 下登记的测试用户                |
| `grant_seed_global_permissions.gql`                                             | 给测试用户授予全局开发测试权限               |
| `prepare_seed_operation.gql`                                                    | 在发送业务 mutation 前保存输入和 command ID  |
| `seed_operation_result.gql`                                                     | 读取已登记业务操作的结果                     |
| `prepare_seed_article.gql`、`begin_seed_article.gql`、`record_seed_article.gql` | 记录文章创建意图、发送前状态和已确认文章引用 |
| `prepare_seed_comment.gql`、`record_seed_comment.gql`                           | 记录评论创建意图和已确认评论引用             |
| `prepare_seed_home.gql`                                                         | 准备本地开发用的常驻 home 内容               |
| `preview_seed_cleanup.gql`、`apply_seed_cleanup.gql`                            | 预览或执行某个 run 的清理                    |

Dev Hub 会组合这些原子操作。例如 `pnpm seed comment create` 先登记待发命令，随后用用户 Bearer 调用 Content Publisher，成功后再登记评论引用。文章命令也会先登记操作，再经 Publisher 创建文章，最后保存文章引用。`cases/prepare.ts` 则组合创建测试账号、社区和权限的步骤。
