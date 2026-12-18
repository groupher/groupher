# BE-02 命名与身份迁移实施记录

## 迁移计划

新增迁移 `20261218000200_rename_observer_to_monitor.exs`，不改写历史迁移。
Ecto DSL 无法表达 PostgreSQL schema 改名，因此本批明确使用的 DDL 为：

- `SET LOCAL lock_timeout = '5s'`，避免静默长期等待其他环境事务。
- `ALTER SCHEMA observer RENAME TO monitor`，回退执行反向改名。

schema 重命名原地保留对象 OID、数据、外键、索引、序列和授权。对象名残留以实际 catalog 盘点决定；不得盲目重建或清表。
持久化 Gate action 在 `cms.passports.rules` 和 `passport.global_passports.permissions` 内递归迁移精确值；冲突即失败，不能覆盖另一目标授权。全局 Passport revision 在变更时递增。
Oban worker 及 args 按精确领域映射迁移；已完成任务也保留原身份与状态。环境字符串、检测器业务标识与问题 ID 不改写。
所有数据转换使用 Ecto 查询，不通过 SQL 文本替换 JSON。

## 目标与恢复基线

本地主库只读盘点：PostgreSQL 14.23，869 个迁移，最后版本 `20261214001100`，Observer 11 张表。
只读 `pg_dump` 备份位于私有且忽略的 `.playwright/monitor-v3/private/pre-v3.dump`，不提交数据转储。
副本 A：本 worktree 的独占 dev 库（由 Dev Hub 验证归属后创建）；恢复前确认业务表数为 0。
备份 1,675,204 bytes，1.79 秒；恢复 A 退出码 0，2.54 秒。
原始备份保持不变供 BE-08 副本 B 使用。

## 验收状态

本批迁移、权限与任务对账、对象身份往返、空库及实际备份恢复均已执行通过，具体结果见下方记录。
历史迁移 `20261217000500` 明确禁止原地回退，若恢复至原始副本基线，必须按其合同从备份恢复，不能伪造 down 成功。

## 已取得的验证

- 隔离测试库命名迁移通过；Monitor、MCP 采集和凭据入口回归 74 passed，7.9 秒。
- Dash、Core 类型检查通过，GraphQL 生成覆盖检查通过（79 个源文件）。
- MCP Worker 5 个测试文件、39 个测试通过；来源页面 1 个文件、8 个测试通过。
- 副本 A 从源库备份升级至 882 个迁移、12 张 Monitor 表；原有 11 张表全部原列、行数与内容指纹通过对账。
- 历史迁移 `20261217000100` 将 Findings source 从 community 改为 logs，指纹对照只逆向规范化该已知变换，其余原列不放宽。
- Catalog 没有含 observer 名称的业务对象。详情见 `be02-a-before.json`、`be02-a-after.json`。
- 受控夹具验证全局权限、社区嵌套规则、全局 revision、Oban worker/args 在升级与回退后的精确值；环境 production-cn、检测器标识、任务身份与已取消状态均保留。夹具随后已恢复。
- 独立开发库命令显式使用 DB_POOL_SIZE=5，避免其默认 50 连接挤占本机其他环境；不调整共享库或其他进程。

工具命令注意：定向 Vitest 直接使用 `pnpm exec vitest ... run <file>`。一次多传分隔符启动了全套前端测试，已停止该任务自有进程；该次中断不计为全套验收。日志中发现的 Kanban Sections 和 Ticket loader 失败尚未纳入本轮通过结论。

- 原地往返演练确认 schema OID、66 个对象 OID 和 12 类记录身份完全一致。
- 恢复验证：经 Dev Hub 回收并重建任务独占 dev 库，原始备份恢复耗时 5.22 秒；869 个原迁移、11 张表及全部原列指纹与初始基线一致，见 `be02-a-restored.json`。
- 源库存在 owner 自授权的显式 ACL；`--no-acl` 恢复后的表示可能为默认 ACL。已按实际展开后的授权逐项比较，schema 与全部业务表的有效权限完全一致，见 `be02-effective-privileges.json`。不是仅凭 owner 相同推断。
- 当前代码新增环境身份回归后，后端相关测试 78 passed，8.4 秒。
- Dev Hub 服务定义及隔离环境测试 11 passed。

- 当前实现从全新隔离测试库完整执行 882 个迁移，32.22 秒，12 张 Monitor 表均为空，见 `be02-empty-final.json`。只读审计脚本的 JSON 数值转换错误已修正并重跑审计，无需重跑已提交的迁移。
- Auth 生产配置 2 个测试通过；Edge Router 34 个测试通过。
- 领域旧名扫描无运行时残留；允许的旧配置引用用于验证拒绝兜底，见 `be02-naming-scan.json`。历史文档只更新失效的源码链接，保留原叙述。

- `pnpm docs:check` 全部通过；历史文档失效链接已修正，未修改历史 migration。

## 工具链及提交

命名批次本地提交 `0e68f8dc3`。重试前缩短了超过 72 字符限制的 commit 标题；没有绕过钩子。
第二次标准钩子使用任务私有 Node 26.15.1 / pnpm 12.25.1 并通过。Node 分发包官方 SHA-256 为 `61736b6519adcc3142aba5a7cffe0763cd750f96b58a27ea4c95f109d9fe6515`，实际匹配。
前端 lint 保留已有原生交互及 Link 的可访问性 warning，FE-02 / FE-03 仍须随组件整合和实际浏览器验收处理，不能将命名检查通过视为界面完成。
