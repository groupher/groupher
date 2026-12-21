# Monitor V3 前端实施与自主设计评审

状态：FE-01/02/03 已通过。设计评审由用户授权 Agent 自主执行，截图均已亲看；不表示用户亲自确认或已部署生产。

## 交付与验证

Overview、Logs、MCP、API 四页及 Monitoring 菜单已接入真实后端。三来源独立请求和权限门禁；Finding→Evidence→Record、直接 Record、多级关联共用单层 Drawer，URL、浏览器 Back、滚动及焦点恢复已实跑。平台 API-only 不被 MCP 权限阻挡；原平台 MCP Preview、复发审阅和处置入口保留。HTTP、执行结果和逐条准入决定分别显示，采集不足和未知指标不填零、不冒充健康。

| 验证             | 实际结果与证据（路径相对仓库）                                                                                                                                                                                                                                                                                                              |
| ---------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 正式原生业务场景 | **8/8，3.6 分钟**；`.playwright/monitor-v3/scenarios-native-final-2/e2e/report.json`、同目录上层 `plan.json`、`fe-formal-native-2.log`。源码冻结，结束指纹一致。覆盖三来源/社区隔离、API 三决定、Logs/MCP 全链、权限、四页窄屏及单来源失败重试。                                                                                            |
| 最终平台真实处置 | **1/1，58.6 秒**；`fe-platform-disposition-native-3.log`、`fe-platform-disposition-evidence.json`。真实初态 IGNORED/version3，审阅真实新复发→原 UI Reopen/version4→Resolve/version5；真实旧 Evidence token 返回 `finding_snapshot_stale`，真实旧 endCursor 返回 `finding_query_snapshot_stale`，UI 清游标回首页恢复。没有强制重置生命周期。 |
| API 自然检测问题 | `api-real-cron-confirmation.txt`：两个真实 Cron 完整窗口 hits1→hits2，active=true。实际问题 `4cb503aa-3307-4591-bd4f-6bf30086c9b6` 已完成 Finding→Evidence→真实 Record→返回，检测时与当前重查时间分列。未强制 API coverage。                                                                                                                |
| 组件与协议       | 最终组件批次 **10 文件 38/38**，`fe-final-component-tests.log`；API 午夜/游标聚焦 **5/5**，`fe-api-clock-tests.log`；最终分组空态/展开收起 **9/9**，`fe-empty-group-tests.log`；Clipboard **2/2**。不替代真实网络验收。                                                                                                                     |
| 静态及构建       | Dash type-check、定向 lint、场景登记和文档检查通过，见 `fe-final-types.log`、`fe-final-lint.log`、`fe-scenarios-check.log`、`fe-final-docs.log`。生产构建通过，`fe-final-build.log`；构建对应最终原生场景前批次，后续仅午夜、长 ID 样式和分组空态/收起小改，以针对检查验证，未重复完整构建。                                                |

上述 `fe-*` 文件均位于 `.playwright/monitor-v3/`。正式只读 8/8 报告保留原 revision；随后单次写分支因实际历史初态修正了 harness 前置条件，未修改产品生命周期或重跑已通过八项。最终证据的长期状态由总体实施记录和仓库提交记录共同界定。

## FE-01：成熟界面对照与真实原型

写组件之前实际浏览 owner 的 `/home/assets`，亲看同尺寸 **1440×1000** 基线 `fe-assets-baseline-1440.png`；复用 Portal 间距、细 Tabs、轻量 divider、项目 Toolbar/Input/Select/Button/Drawer/CopyButton 和独立 Salon。未用原生按钮自制筛选。

三种真实原型完成同尺寸自审：

- Logs：`fe-logs-final-en-light-desktop.png`，投影持续失败、未知影响、历史 firstSeen 与当前 lastSeen 分列。
- MCP：`fe-mcp-final-en-light-1440.png`，真实 days 参数错误、invalid_input、Rejected、失败阶段 parameter；原生场景另覆盖 Finding→Evidence→真实调用。
- API：`fe-api-reviewed-desktop.png`，HTTP 200/PARTIAL_FAILED/错误1/根字段3/三条可区分决定；`fe-api-final-finding-drawer.png`、`fe-api-final-evidence-record.png`、`fe-api-final-evidence-return.png` 为自然检测问题实际钻取。

首轮发现并修复行对齐、固定 detector 标题双语、决定身份不可区分、延迟 Portal 焦点和浏览器返回焦点问题。最终实际 API 证据列表又暴露长 Request ID 溢出，已以 Salon 换行最小修正，亲看 `fe-api-evidence-wrapped-final.png`：完整 ID 可读，日期独立，无遮盖或水平溢出。没有修改历史业务标题和数据库日期。

## FE-02/03：真实交互、权限和视觉验收

- 正式原生场景逐一打开三个真实允许决定，始终单 Drawer；Back 恢复关联按钮焦点，刷新可从 URL 直接恢复，列表 HTTP Requests 筛选不被 Decision 详情污染。`recordType` 与 `detailRecordType` 分离，选集仅提交当前列表类型支持的字段。
- 真实 only-mcp 仅请求/显示 MCP；no-access 明确拒绝社区 API；platform-api-only 可访问平台 API，同时被社区 API 和平台 MCP 拒绝；切换另一社区不泄漏 Home 数据。
- `fe-summary-api-network-abort.png` 为**明确的浏览器 API Summary 网络 abort 故障注入**：Logs/MCP 真实数据仍可用，取消注入后点击 Retry 取得真实 API 响应，没有 mock 成功数据。普通网络错误在原位置重试；游标换代明确提示并回首页。
- 已亲看四页中文暗色 **390×844** 整页：`fe-overview-final-zh-dark-narrow.png`、`fe-logs-final-zh-dark-narrow.png`、`fe-mcp-reviewed-zh-dark-narrow.png`、`fe-api-reviewed-zh-dark-narrow.png`。监控路由正文 358px，筛选/长文本自然换行，无页面横向裁切；英文浅色桌面同 AssetsHub 尺寸对照。主题仅 emulateMedia，不改系统；全局 lang 保留且不进入业务 GraphQL filter/cursor。
- `fe-logs-earlier-group-final.png` 真实 **Earlier0** 显示空态，`fe-logs-unknown-expanded-final.png` 真实 **Unknown1** 展开原记录，`fe-logs-unknown-collapsed-final.png` 收起仅保留标题。计数来自服务端；loading/error 不显示伪造零。没有正向 Earlier 历史成员数据，不能声称验证了有数据的 Earlier 组。

## 环境修复、失败记录与边界

secondary 初始 stopped，primary checkout/角色未切换；原状态保留于 `fe-primary-before.txt`，最终由主代理公开 down 恢复。任务私有 pnpm shim 缺 shebang 导致 spawn ENOEXEC，仅修任务私有工具链。alias 串行 CLI 启动瓶颈改为 ownership 全量预检后最多四条并发、等待 writer 完成才解锁，DNS/TLS 校验不变。

实际 alias 探针 `HEAD /` 误入 SSR 并超时，改为 `HEAD /health`，保留既有 1500ms、DNS/loopback/SNI/CA/x-portless；代理身份验证与应用真实健康各自判定。DevHub type-check、managed browser 边界 **29/29**、Portless **25 通过/1 原平台 skip**。公开重启加载后，第一次 formal 冷次 409 已保留失败记录并停止 owned runner；主代理测同预算九个 required aliases 两轮均通过，随后冻结重跑的 final-2 正式 **8/8** 成功。未盲增预算或把失败算通过。

Logs/MCP 问题样本来自明确标注 controlled-local-v1 的本地受控规则流程，只证明交互及规则输入，不证明自然日采集完整。API 记录来自真实 Plug，API 问题来自真实 Cron 双窗口；当前自然日 collector 起点晚等缺口继续如实显示未知/不可用，不裁剪窗口伪造覆盖。真实 MCP 生产者、后端全回归和最终运行环境恢复由主代理独立记录，本页不替代其证据。
