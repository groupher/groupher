# 排查本地登录

按 [Dev Hub 指南](../../../../docs/architecture/dev-hub-local-environment.md)只读查看状态和日志，或在需要时恢复运行环境。用 [seed](../../seed/SKILL.md)准备测试用户。需要用户会话时使用托管的浏览器命令；测试登录流程本身时，从真实登录页进入。固定的 local-debug、local-passport-admin 登录方式及其开关均已移除。

参阅[本地身份手册](../../../../docs/auth/local-test-users.md)，按故障所在环节排查：

- 找不到测试数据路由时，确认当前使用开发入口，通过 Hub 重启负责该路由的服务。生产环境和 Worker 中不应开放这些路由。
- 出现 `local_test_environment_required` 或 `local_test_database_required` 时，修正实际的本地环境或数据库身份，不要添加强制覆盖开关。
- 出现 `local_test_community_admin_required` 时，核对指定用户及其社区成员关系，不要自动授予 lord 权限。
- 浏览器登录成功但 Workspace SSR 失败时，单独检查 Workspace 的 GraphQL 和服务认证配置。Workspace 仍然需要自己的服务凭证。
- Cookie 或会话刷新异常时，检查是否使用规范的本地 HTTPS 主机、正常的 HttpOnly Cookie，以及选定的浏览器配置文件。不要将 Cookie 复制进代码，也不要输出令牌或会话引用。

托管服务从 Hub 的私有状态获取环境配置，不读取应用 dotenv 文件。服务启动时，Dev Hub 会准备并复用服务身份。配置变更后只重启受影响的服务。修复或登录未获授权时，保持只读排查。
