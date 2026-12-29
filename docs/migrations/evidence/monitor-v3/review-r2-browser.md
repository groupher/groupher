# 第二轮修复后的浏览器联合回归

在任务 secondary worktree 使用原公开 Dev Hub 与 Seed 入口完成。本次 dev 数据库独立于完整后端回归的 test 数据库；未操作 primary 服务或生产环境。

## 新运行与同批结果

全新 seed run 为 `r2-monitor-1797735443667`，19个公开准备步骤墙钟251.498秒，身份、权限、邀请、接受与社区创建均真实执行。采用既有 supplied-run 入口，准备耗时单列，不声称默认240秒worker fixture准备通过。token只在准备进程内存中使用，不写入证据。

同批9项原生场景 **9/9通过**，总计 **230.501秒（3.8分钟）**，CLI exit0，规范报告status0、samples9，无workspace drift。源码和文档在计划开始前直至报告完成保持冻结；报告基线为`324725cbe9a715c6da7f32f9264b100b16ac26c7`，实际工作区revision为`8bfc607969a498b974be5a8cafead32e3baa9e8da4878c729cd64073f1bcfcbb`。本轮不是拼接多个批次的9项结果。

规范报告：`.playwright/monitor-v3/r2-scenarios-final/e2e/report.json`，日志：`.playwright/monitor-v3/r2-browser/scenarios.log`。

| 场景                   | 结果                                                   |
| ---------------------- | ------------------------------------------------------ |
| monitor.overview       | 三来源独立授权/加载、社区隔离通过                      |
| monitor.api-record     | HTTP、执行、三条准入决定、单层Drawer通过               |
| monitor.finding-record | Logs Finding→Evidence→Record→返回通过                  |
| monitor.permissions    | 无权来源及平台API-only通过                             |
| monitor.narrow-locale  | 四页中文暗色窄屏无溢出通过                             |
| monitor.mcp-record     | 参数拒绝与授权拒绝区分、真实调用详情通过               |
| monitor.platform-mcp   | 既有产品预览、人工处置及证据读取通过                   |
| monitor.source-retry   | 实际单API Summary网络abort、其他来源保持、真实重试通过 |
| monitor.runtime-status | 页面与真实GraphQL响应同时显示expired/stale通过         |

## 实际截图亲检

以下4张均由执行Agent实际查看，已从默认runner目录复制保留，不声称用户人工确认。

- MCP参数记录（私有截图`.playwright/monitor-v3/r2-browser/screenshots/dash-monitor.live-MCP-para-a4daf-separate-from-authorization-fullstack--mcp-prototype-en-light.png`）：Rejected、parameter、invalid_input和days参数清楚分列。
- 平台MCP旧问题（私有截图`.playwright/monitor-v3/r2-browser/screenshots/dash-monitor.live-platform-d7c27-manual-disposition-controls-fullstack--platform-mcp-preview.png`）：真实历史问题仍显示12 calls，Evidence明确提示历史成员不完整、只展示留存样例，未把一个样例冒称全部证据。
- 独立API错误（私有截图`.playwright/monitor-v3/r2-browser/screenshots/dash-monitor.live-a-contro-bedb8-ies-against-the-real-server-fullstack--api-summary-network-abort.png`）：API单独显示错误与Retry，Logs/MCP仍可读。
- 运行状态（私有截图`.playwright/monitor-v3/r2-browser/screenshots/dash-monitor.live-expired--6891f-cit-in-GraphQL-and-the-page-fullstack--runtime-status.png`）：Logs显示结果过时，API同时显示期限过期与结果过时；采集覆盖不可证明时仍保留不可用提示和未知比率，没有补0。

## 启动、迁移与恢复

初始Hub与服务stopped。首次公开`up --full`未在原startup预算内ready，失败保存在`r2-browser/up.log`；registry自动清除失败run后，同一公开入口、相同预算重试成功。日志仅证明首轮未ready，未把冷编译、事件循环或DNS/TLS假设写成确定根因。未提高timeout、替换URL、改端口或关闭TLS校验。

公开`db migrate --target dev`成功应用到889，随后公开`start dash`成功。迁移进程在正常编译期间等待，未触碰test库或另起unmanaged服务。

[恢复实测JSON](review-r2-runtime-restoration.json)：新run公开预览清理后apply成功、browsers-clean成功、close封存4用户；公开down返回stopped true。registry无本checkout运行，4321和12159–12180共23端口无监听。其他registry运行逐项完全一致；primary前后公开status及URL完整JSON相同。所有env文件字节SHA256前后一致，无临时配置遗留。截图、日志、已迁移独立数据库和worktree按授权保留，未push。
