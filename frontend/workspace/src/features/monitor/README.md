# Monitor Workspace

本模块实现 Dashboard 的运行监控入口。FE-01/02/03 已完成真实联调和授权的 Agent 自主设计评审；验收范围与限制以[前端证据](../../../../../docs/migrations/evidence/monitor-v3/frontend.md)和[总体实施记录](../../../../../docs/migrations/evidence/monitor-v3/progress.md)为准，不代表已部署生产。

## 入口与职责

[四页路由](../../routes/$community/monitoring)保存筛选、时间窗、分组游标、Finding、证据和 Record 导航状态；[MonitoringLayout](MonitoringLayout.tsx)在来源容器挂载前检查来源权限。Overview 用[各来源摘要适配器](summary-sources.ts)和[SourceSummary](SourceSummary.tsx)分别请求、加载及重试，无权来源不挂载，单个来源失败不阻断其他来源。

[FindingBrowser](FindingBrowser.tsx)共享全量分组、组内分页、证据快照失效恢复及面板导航。[finding-source](finding-source.ts)只声明共享展示协议；[Logs/MCP 适配器](sources.ts)和 [API 适配器](api-finding-source.ts)保留各自的 GraphQL 操作、业务行、证据和权限范围。分组计数来自独立服务端查询，选择 EARLIER 或 UNKNOWN 时直接请求该组，不从当前页成员推算数量。选中分组可展开或收起；仅在真实列表成功返回空结果后显示零计数和空态，加载及失败不伪装成零。

[ObservationPanel](ObservationPanel.tsx)复用公共 [Drawer](../../../../core/ui/Drawer)；Finding→Evidence→Record 和 Record→Related→Record 始终只有一层面板。URL 保留上层游标和返回位置；关闭、Escape、Tab 闭环及焦点回收在面板内统一处理。各来源的 Record Details 自己引用 Salon，不向下传 `s`。

## 数据与交互合同

- `eventId`、`callId`、API 的 `recordType + recordId` 和 `findingId` 各自识别不同对象。可信 Request ID 最长 128 字符；所有公开请求关联字段统一使用 `requestId`。
- API 的 HTTP 状态、执行结果及逐条准入决定分别显示。HTTP 200 可以对应 PARTIAL_FAILED；拒绝决定数不替代执行错误数。关联决定续页沿用详情返回的 Request ID、窗口、游标及快照，不按页面自然日另造窗口。
- API 证据的 `detectedRecord` 是检测时快照，证据条目自身是当前可见记录。日志的 `detectedStatus`、`currentStatus` 和 `recheckedAt` 同样保持各自语义。证据留存过期单独提示。
- 人工 `status` 和检测 `active/evaluationStatus` 独立显示与筛选。最近成功检测、运行中或过期尝试、样本不足、未采集、采集失败和规则版本变化分别展示；零条活跃问题本身不代表健康。
- [apiDayWindow](api-time.ts)按浏览器时区生成自然日 UTC 边界，夏令时保留实际 23/25 个小时桶。比率按后端 `ratioPpm` 转百分比，nullable 指标和时间桶不填零；[API 趋势](ApiTimeChart.tsx)在未知桶断开，没有可比桶就省略图表。
- 条件写入 URL 后向服务端请求完整选集，不在当前页做本地筛选。Logs 用户登录名筛选需额外的 logger 用户读取权限。切换来源回收上一来源 ID 和游标，切换社区或账号使用独立 Query Key。

## 修改与验证

修改选集后运行 `pnpm graphql:codegen`，保持 [queries](queries.ts)、公共 [Logs queries](../../../../core/schemas/pages/logger.ts) 与生成产物一致。后端合同入口见 [Monitor 指南](../../../../../docs/monitor/README.md)。

```bash
pnpm --filter @groupher/frontend-workspace type-check
pnpm exec vitest --config frontend/core/vitest.config.mts run frontend/workspace/src/features/monitor
```

代表性测试包括 [来源导航与分组](SourceObservations.test.tsx)、[HTTP 200 部分失败与三个决定](ApiRecordPanel.test.tsx)、[ID 校验](search.test.ts)、[夏令时](api-time.test.ts)和[跨午夜时钟](useMonitorClock.test.ts)。这些是组件/协议测试；浏览器验收必须使用真实 GraphQL、受控本地账号和真实 fixture，不能把网络 mock 算作联调结果。

本地浏览器通过 Dev Hub 的 `user open`、`user ui` 操作，遵循[本地测试用户手册](../../../../../docs/auth/local-test-users.md)。`snapshot` 同时生成受管截图；证据只存 `.playwright/`，Agent 必须亲看截图，并与同视口 AssetsHub 基线比较。

API 列表的 `recordType` 与 Drawer 的 `detailRecordType` 分别保留列表和当前详情类型；进入关联决定不会改变后台 HTTP Requests 的过滤条件。后端选集只发送当前列表类型支持的字段。列表遇到 `api_snapshot_changed`、`invalid_api_cursor` 或 Finding 游标换代时明确提示，从首页重新加载；普通网络错误在原位置重试。

原生业务场景登记于 [Monitor registry](../../../../../scenarios/registry/monitor.json)，运行和数据准备见[场景清单](../../../../../scenarios/README.md#monitor-运行监控)。真实浏览器首次验收捕获并修复了浏览器 Back 的关联决定焦点回收缺口；最终 8 个原生场景全部通过；另一次平台 Reopen→Resolve 验收通过，覆盖真实旧列表游标及 Evidence token 失效和 UI 恢复。API 自然 Cron 双窗口生成的问题已完成 Finding→Evidence→Record 实际钻取，详见证据文档。
