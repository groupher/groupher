# P0.5 · MCP 操作合同基线

基准为 `911e70c76` 加 worktree 原有未提交扩展。扫描器读取 Phoenix 当前操作名、TS Registry、固定文档及已生成目录。结果以[逐工具快照](graphql-operation-contracts-p05.json)保存。每行包含工具名、操作名、领域、变量与输入 Schema、固定选集、公开输出字段、校验覆盖、权限及注册方式。领域是本报告的分组；固定文档和权限来自 Phoenix 导出；TS 的额外限制、输出 Schema 及字段名单目前独立维护。

| 领域     | 登记 | 默认与 HTTP | 本地写入开关开启 |
| -------- | ---: | ----------: | ---------------: |
| 身份     |    2 |           2 |                2 |
| 分析     |    8 |           8 |                8 |
| 公开内容 |   11 |          11 |               11 |
| 公开工单 |    7 |           7 |                7 |
| 内部工单 |    6 |           6 |                6 |
| 工单命令 |   16 |           0 |               16 |
| 监控     |    3 |           3 |                3 |
| 合计     |   53 |          37 |               53 |

Phoenix、Registry 和静态目录之间无缺项。53 项的目录输入、公开字段及权限与 TS Registry 一致。此一致性检查比较当前产物与其消费者，不能证明 TS 和 Phoenix 的行为等价。

- 51 个工具返回原样结果，2 个工具执行映射。`current_user` 返回 `login`，`list_authorized_communities` 返回 `communities`。原样结果的公开字段与 GraphQL 选集相符。
- 13 个工具有已选择但未进入结构校验的字段，集中在分析错误详情和分页的游标、页数、总量等字段。快照列出具体字段。路径覆盖统计不能证明各联合类型分支、标量类型、空值或业务状态齐备。
- `community_analysis_overview` 和 `community_analysis_pages` 在启用 Feedback 时可追加 `callRef`。Feedback 和 `find_queries` / `run_query` 不计入默认工具总数。

## 可复现差异

| 样本                                                | TS 输入或结果                               | Phoenix 或实际交付                                                                                   |
| --------------------------------------------------- | ------------------------------------------- | ---------------------------------------------------------------------------------------------------- |
| `search_internal_tickets` 输入 41 个汉字            | 接受                                        | 123 字节超过 120 字节，固定操作校验返回 `malformed`                                                  |
| `add_ticket_update` 输入 1334 个汉字                | 接受                                        | 4002 字节超过 4000 字节，固定操作校验返回 `malformed`                                                |
| `update_ticket` 只传定位与版本                      | 接受                                        | 缺少变更字段，固定操作校验返回 `malformed`                                                           |
| `update_ticket` 将 `plannedStartAt` 显式设为 `null` | 接受                                        | 固定操作校验接受；此处只验证输入，未执行或读回写入                                                   |
| `list_articles` 上游返回数字 `endCursor: 42`        | 结果 Schema 接受                            | 实际 handler 向客户端交付原始数字游标                                                                |
| `update_ticket` 的渠道表达                          | 静态目录显示 `mcp:write` 和 `ticket.update` | SDK 默认及 HTTP 均不注册，启用本地写入后注册。Phoenix 另核验手动凭据类型与后端开关，属于源码核对范围 |

SDK 注册通过真实 `tools/list` 调用验证，覆盖默认、手动写入开关与 HTTP transport。HTTP 探针复用实际 handler，未走 OAuth 身份签发。Phoenix 的输入探针调用 `Operation.validate/2`，仅使用内存中的社区 Grant，不建立测试账号或执行领域读写。因此不把 53 项算作真实业务调用覆盖。

## 复跑

这份快照记录 P0.5 和 P0.6 的目录格式。P0.7 起授权改为结构化字段，跨阶段比较时以非授权字段和注册计数核对行为保持。

从 worktree 根目录运行。使用已经配好的 Bun、Mix 依赖与 linked checkout 测试配置。脚本以 `MIX_ENV=test` 启动 `mix run --no-start`；发现差异仍正常输出报告。只有扫描本身无法完成时才返回失败。

```sh
bun backend/mcp/test/report-contract-baseline.ts > /tmp/groupher-p05.json
cmp /tmp/groupher-p05.json docs/architecture/roadmap/graphql-operation-contracts-p05.json
```

本次连续两次报告字节一致。未修改业务、生成合同、CI 或严格门禁。

`pnpm docs:check` 的现有失败发生在 `check:backend-context-v2`。基准 worktree 中的 `backend/api/lib/groupher_server_web/resolvers/cms/mcp_content.ex` 有 15 处严格 `context_boundary` 命中，涉及 `CMS.Communities.Enable.thread?`、`CMS.FrontDesk` 和 `CMS.Dashboard.PagiMode.for_community` 的直接调用。保留给 P0.6 处理。
