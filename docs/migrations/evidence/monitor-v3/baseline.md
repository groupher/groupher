# BE-01 基线记录

基线 `79f8b1efa5803d15d5ddcb1c329039c126101ff5`。

## 本轮执行

- Dev Hub secondary 登记：`f9fb3a1bf91ac25b`。
- 隔离测试库：`groupher_groupher_f9fb3a1b_f9fb3a1bf91ac25b_test`。
- `MIX_ENV=test mix ecto.migrate` 从空库完成全部历史迁移，退出码 0。
- 三组基础测试（scopes、findings、mcp_findings）：25 passed，2.3 秒。
- 测试与迁移短暂重叠导致 PostgreSQL 连接数告警，后续数据库检查串行执行。
- 12 个现有模型及字段见 `baseline-models.json`。
- pnpm 离线安装及 GraphQL 生成通过；目标拥有自己的 workspace 链接。
- 锁文件、workspace 清单、根 package.json、mix.lock、mix.exs 与缓存来源相同。
- 后端 deps、_build 使用 APFS 克隆到目标独占路径；Mix 正常重新编译 1557 个文件。
- 实测工具链 Node 24.12.0、pnpm 12.0.0、Elixir 1.20.5 / OTP 29。根清单要求 Node 26、pnpm 12.25.1，最终验收须解决该差异。

## 当前合同差距

- 请求没有 completed_at 或独立执行结果；HTTP 200 不能用于推断执行成功。
- complete 在更新零行时也返回成功；reserve 冲突不核对凭据身份。
- assign_community 遇 errors 跳过归属；仅靠成功字段不能支持失败率分母。
- Access 没有独立阶段；渠道拒绝与字段授权不可混算。
- Findings Workflow 发布时批量 deactivate_open；review_update 按候选是否存在重算 active。
- DetectorState 仅记录成功进度，无尝试身份、期限或分组修订基线。

这些是源码检查结果。90/10 回放、阶段比率、SQL 性能与迁移副本尚未验证，BE-01 尚未完成。
