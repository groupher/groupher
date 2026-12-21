# BE-03 API 采集合同与证据

状态：采集实现及本批验证通过。V3 统计、检测及前端尚未完成，不能据此声称整体交付。

## 数据合同与历史资格

所有时间为 UTC；发生时间按服务端入口确定，完成时间仅首次完成由服务端写入。新增 migration 为 `20261218000300`，历史行不回填。

| 数据库字段                                      | 领域语义与可空性                                                     | GraphQL / 前端状态                             | 资格或权限                                             |
| ----------------------------------------------- | -------------------------------------------------------------------- | ---------------------------------------------- | ------------------------------------------------------ |
| api_requests.id / request_id                    | 独立 UUID 主键 / 服务端可信请求 ID；请求唯一                         | BE-04 已提供 recordId / requestId              | 每条记录独立经过 Monitor Gate                          |
| environment                                     | 实际部署身份，沿用原值                                               | 不对外筛选环境                                 | 服务端固定，不接受调用方覆盖                           |
| community_id                                    | 全部真实目标确认一致；未确认空                                       | 不公开凭据授权集                               | 社区只读取真实目标相符行                               |
| credential_id / community_ids                   | 计量身份 / 凭据授权集合；不证明实际目标                              | 不返回授权集合；BE-04 已实现凭据筛选独立授权   | 未完成预留仍保留计量资格                               |
| occurred_at / completed_at                      | 开始时间 / 首次响应生成时间；历史完成时间空                          | occurredAt 已有；completedAt 已在 BE-04 已暴露 | 固定检测截止时必须有可靠完成时间                       |
| status / duration_ms                            | HTTP 响应生成状态 / 整体耗时；缺失不填 0                             | status / durationMs 已有                       | 每请求最多一个耗时样本；历史有效状态可用于范围统计     |
| execution_status                                | succeeded / partial_failed / failed / not_executed / unknown；历史空 | BE-04 已暴露独立执行结果                       | 不能用 HTTP 推断，5xx 与未知排除执行失败率             |
| execution_error_count / execution_error_classes | 实际错误数量 / 去重有界分类；异常数量未知                            | BE-04 已暴露脱敏摘要                           | 无原始报文、变量和错误消息                             |
| operation_type / root_field_count               | 服务端规范根字段分类或 mixed / unknown；实际投影根字段数             | BE-04 已暴露                                   | 请求始终只计一次；客户端别名、operationName 不创建分组 |
| access_complete                                 | 本次全部根字段决定是否成功记录；历史空                               | BE-04 已暴露                                   | 不完整时不能报告正常准入覆盖                           |
| credential_access_events.id / request_id        | 决定自身稳定 ID / 可授权关联的请求 ID                                | BE-04 已提供决定 ID 与链接                     | 混合请求的可见决定不授予完整请求读取                   |
| stage / response_key                            | 服务端产生的四阶段 / 根响应键 SHA-256；历史空                        | BE-04 已暴露 stage；不显示客户端别名           | 未知阶段不得推断字段授权；不把认证拒绝混入字段率       |
| action / result / reason                        | 服务端 action、allow / deny 与原因                                   | 既有字段                                       | 按每条决定自身可信社区授权                             |

当前生产 API 只显式开放 `query.analysis_trends_overview`。其分类来自服务端注册字段，不读取凭据授权推定操作。三种操作、多根部分失败回归使用真实 Plug、Absinthe、Passport 和数据库，测试专用 schema 明确注册三字段；没有扩大生产 API 来制造验收数据，也没有声称它是最终浏览器证据。

## 写入与失败边界

- reserve 只接受计量身份及开始时间，拒绝注入完成值，冲突核对环境、凭据和授权集合。
- 执行前一次 target 更新把真实单社区绑定预留；不重复执行公共 Gate，不把内部资源读取当作读取授权。
- complete 在单条条件 UPDATE 原子写入首次全部结果；两个独立数据库连接并发时只保留一套完整结果。
- 错误及 exit(:timeout) 使用原 conn 的真实错误响应回调，不提前猜测 500。连接断开时记录响应生成而非交付确认。强杀进程或从未运行回调仍可能留下预留，BE-05 必须检测不完整覆盖。
- 预留失败返回 503 且没有用 record 绕过；完成和决定写入故障保持业务结果，通过独立于 Repo 的 Telemetry / ETS 报告。
- ETS 是本节点自启动以来的事实，按环境、来源、mode、真实范围隔离；未知归属只进入平台，不伪装成全局持久化或多节点总计。
- 30 天清理保护未完成预留及当前 UTC 月内凭据用量。未新增独立计量表。

## 已执行回归

`MIX_ENV=test mix test test/groupher_server/monitor/api/persist_test.exs test/groupher_server/monitor/collection_test.exs test/groupher_server_web/api_observation_test.exs test/groupher_server_web/credentials_test.exs`：54 passed，6.7 秒（2026-12-18，添加连接关闭专项前）。

覆盖 90 成功 + 10 失败完整单社区归属，100 次根决定 95 allow / 5 deny 加 900 次无效凭据，HTTP 200 部分失败 / 三操作 / 三决定，全部失败、混合社区、fragment / alias / skip、真实 500 / timeout、写入故障与无泄露。计数均限定夹具所属身份。

连接关闭专项 12 passed，3.5 秒。共享 Monitor、MCP、Passport、Credential、GraphQL transport 和请求日志回归 134 passed，16.9 秒。第一次共享回归为 133/134，其中 MCP 双池限流因本机 PostgreSQL 总连接耗尽失败；只将本任务测试进程池缩到 5 后通过，未停止其他工作区服务。随后销毁并通过 Dev Hub 重建本任务测试库，空库完整执行 883 迁移后，MCP 双池限流单独 1 passed，1.0 秒。API 事实字段 down/up/down/up 通过，历史新增字段全空、计量身份及原 HTTP 事实不变。`docs:check`、`mix compile --warnings-as-errors`、`mix lint.style`、`mix lint.context` 和 `mix lint.db_columns` 通过；格式与 staged diff 检查通过。

同输入服务端 SQL 实测（本机受控样本，非生产校准）：

| 场景         | SQL 数量 | SQL 总耗时 µs | 请求耗时 µs |
| ------------ | -------- | ------------- | ----------- |
| 单社区成功   | 12       | 5610          | 8248        |
| 字段拒绝     | 6        | 1073          | 2106        |
| 批量操作拒绝 | 6        | 1304          | 2010        |
| 复杂度拒绝   | 5        | 764           | 29020       |

正常请求的 SQL 包含一次执行前可信目标 UPDATE 和一次原子完成 UPDATE；计量预留插入及身份核对各一次。拒绝路径没有 resolver 业务查询。测试断言实际 SQL 顺序和两种更新数量。当前生产只开放一个分析字段，当前数据量不支持生产性能结论，BE-08 仍需大样本查询计划和前后对照。BE-05 将复用这些字段实现统一资格谓词和不可靠覆盖的比率禁用；当前测试证明采集事实，并未声称统计 UI 已完成。
