# 第三轮修复后的浏览器联合回归

本次使用任务secondary的公开Dev Hub/Seed入口，dev独立于完整后端回归的test数据库。Hub初始stopped；公开up首次成功，公开dev migrate单次设置DB_POOL_SIZE=2成功应用到890，再公开start dash及新运行准备。

## 新运行和同批结果

新seed run为`r3-monitor-1797741425510`，19个公开身份、授权、邀请、接受、社区和实际Monitor样本准备步骤全部成功，墙钟314.815秒。使用既有supplied-run入口，准备时间单列；默认240秒worker准备预算的结论不从本次准备推导。token仅在准备进程内存中使用。

同批原生9项 **9/9通过，295.687秒（4.9分钟），CLI exit0**。源码、文档和Git在计划前至结束指纹核对期间冻结。基线`c736180f4081a1d7ebda0329c49cb9a3cd34bd12`；实际workspace revision为`0cb1d2eb41667a07e07f285da002bad40c122d1f375d5a39759dc27f91cdbd1a`，结束重新计算与plan、report完全一致。

原生报告`.playwright/monitor-v3/r3-scenarios-final/e2e/report.json`，指纹实测`.playwright/monitor-v3/r3-browser/fingerprint.json`，完整日志`r3-browser/scenarios.log`。结果来自同一批9项。

| 场景                   | 实际结果                                            |
| ---------------------- | --------------------------------------------------- |
| monitor.overview       | 三来源独立授权/挂载及跨社区记录隔离                 |
| monitor.api-record     | 传输/执行/三条决定、单层Drawer与返回                |
| monitor.finding-record | Logs Finding→Evidence→Record→返回                   |
| monitor.permissions    | 明确来源拒绝与平台API-only                          |
| monitor.narrow-locale  | 四页中文暗色窄屏与无横向溢出                        |
| monitor.mcp-record     | 真实调用详情及参数/授权拒绝分离                     |
| monitor.platform-mcp   | 产品预览、人工处置与既有证据                        |
| monitor.source-retry   | 单API Summary真实网络abort，其他来源保留，真实Retry |
| monitor.runtime-status | 页面与真实GraphQL同时显示expired/stale              |

既有FE综合使用Core Vitest配置，9文件45/45通过，6.12秒，日志`.playwright/monitor-v3/r3-frontend-integrated-full.log`。

## 四张截图亲检

执行Agent实际查看以下4张，保存于`.playwright/monitor-v3/r3-browser/screenshots/`。

- MCP参数记录（私有截图`.playwright/monitor-v3/r3-browser/screenshots/dash-monitor.live-MCP-para-a4daf-separate-from-authorization-fullstack--mcp-prototype-en-light.png`）：Rejected、parameter、invalid_input、days独立清楚，单层Drawer可返回。
- 平台既有问题（私有截图`.playwright/monitor-v3/r3-browser/screenshots/dash-monitor.live-platform-d7c27-manual-disposition-controls-fullstack--platform-mcp-preview.png`）：12 calls及历史处置保留；Evidence明确显示成员不完整、仅保留样例。
- 独立API错误（私有截图`.playwright/monitor-v3/r3-browser/screenshots/dash-monitor.live-a-contro-bedb8-ies-against-the-real-server-fullstack--api-summary-network-abort.png`）：API单独错误/Retry，Logs/MCP仍展示真实数据及覆盖不可证明提示。
- 运行状态（私有截图`.playwright/monitor-v3/r3-browser/screenshots/dash-monitor.live-expired--6891f-cit-in-GraphQL-and-the-page-fullstack--runtime-status.png`）：Logs结果过时，API执行超期与结果过时同时可见；不可用比率保留未知。

20成员中4个过留存、16个可读的正确性由900秒窗口的领域/GraphQL、original/recurrence及反向完整可读回归证明，见[第三轮健康证据](review-round3-health.md)。本轮平台截图展示的是既有历史样例。

## 环境恢复

本次run通过公开preview/apply清理、browsers-clean、close及down恢复。最终实测见[脱敏恢复记录](review-r3-runtime-restoration.json)。保留本worktree、独立dev/test、截图和日志；未push或部署。

恢复终检全部通过：公开down实测`stopped:true`且repoRoot精确匹配，own registry run不存在，Hub及已分配服务端口共23个无监听。其他registry run逐项完全不变，primary前后公开status及URL完整JSON相同，所有env文件集合与字节SHA256一致；browsers-clean为true，close为closed/4用户。原生共享runner旧产物已另存，r2证据未覆盖。
