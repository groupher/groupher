# Review 修复后的浏览器联合回归

本轮在已登记的 `monitor-v3` secondary checkout 执行，primary仅只读状态核对。初始secondary无Hub、全部服务stopped；原env字节和SHA256保存在任务忽略目录 `review-runtime/`，不进入提交。

使用公开 `pnpm devhub up --full` 和 `start dash` 管理应用。首次dash依赖启动返回409，Phoenix未在原健康预算内就绪；公共日志证实197文件冷编译，随后同入口重试成功。没有提高预算或另起服务。原始记录为 `review-runtime-up.log`、`review-dash-start.log`、`review-dash-start-retry.log`。

新增 `monitor.runtime-status`，保留原8项场景语义。新的dev-only夹具只为本seed run新建的`monitor-<run哈希前12位>-other`社区准备过期尝试和过时成功结果，不覆盖home或其他run的检测状态。新增场景同时核对真正GraphQL Summary字段和页面文字，保存脱敏状态JSON与截图。`check:scenarios`通过。

本轮最终结果、历史失败及环境恢复分别记录如下。

首次原生批次在浏览器启动前失败：当前bundle Chromium 1255不存在；未执行产品断言。随后使用项目现有 `PLAYWRIGHT_USE_SYSTEM_CHROME=1` 选项。默认新run准备期间，公共CLI每个独立子进程约20秒，而产品请求观察约624ms；Chrome批次在约173秒准备阶段主动中断，避免与外部准备的home Lord身份交错。没有声称默认240秒fixture准备通过或已实际超时，没有增大预算。

后续采用已有supplied-run分支消费本轮全新run，用户创建并行、授权/邀请/接受按实际依赖完成，全部经过公开Seed/DevHub入口。修正该分支的other社区硬编码，使其使用由run确定的有界社区slug，不复用已关闭的monitor-v3 run。外部准备耗时单独报告，不能混入浏览器用例耗时。中断run `e2e-monitor-a7284a2b-7` 单独清理与封存。

外部准备初次社区创建遇到slug长度错误：run28字符加other后缀超过Community.slug上限30。修正为固定26字符、由run SHA256前12位确定的slug，前后端dev夹具采用相同算法。失败操作保留，既有本run身份不重建或改名；新社区创建经原公共业务入口重试。

最终稳定批 `review-scenarios-stable` 原8项全部通过，整批3.0分钟；新增第9项已通过页面expired/stale文字，但追加裸fetch取证被正确返回 `INVALID_CSRF`，所以该批整体8通过/1失败，不能写9/9。修正新增用例为监听页面真实客户端的Logs/API Summary响应，保留产品CSRF流程，只收集detectorRuns白名单数据；只重跑该新增项，不重复已通过8项。

公共规范URL最终在 `review-dash-url-stable.txt` 成功取得。此前API/Dash别名1500ms探针失败均保留；独立进程产品同探针9并发最大219ms，Hub主线程采样225/235在kevent等待，未证实持续JS阻塞，不能将冷编译或事件循环假说写成确定根因。没有修改Portless、预算、证书校验或本地URL分支。

## 最终有效证据

| 范围         | 规范报告                                                                | 实际结果                                                                                                       |
| ------------ | ----------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------- |
| 原8项场景    | `.playwright/monitor-v3/review-scenarios-stable/e2e/report.json`        | 原8个samples均passed，manifest没有workspace drift；整批183.986秒包含新增项的CSRF取证失败，整批状态不能写全绿。 |
| 新增状态场景 | `.playwright/monitor-v3/review-runtime-status-verified/e2e/report.json` | 1/1，manifest status 0；用例33.5秒，原生总56.4秒，GraphQL真实响应与UI同时通过。                                |

因此本轮分列原8/8与新增1/1，不声称同一批9/9。新增单项早期还碰到真实11:15:02 Cron替换刚生成状态的夹具竞争，现场保留于`review-status-cron-failure.md/png`；dev-only夹具在本run专属社区使用版本999，防止真实版本1调度替换展示状态，未修改全局Cron或生产规则。另一次单项报告因文档工作区漂移失效，明确不作为通过证据；最终批在完整冻结工作区完成计划校验。

实际GraphQL白名单数据保存在`.playwright/monitor-v3/review-runtime-status.json`，只记录Summary detectorRuns，不记录headers/cookies/token。`.playwright/monitor-v3/review-runtime-status.png`已由执行Agent亲检：Logs显示执行完成与结果过时，API显示执行期限过期与结果过时；页面仍诚实显示来源覆盖不可证明时的不可用状态，没有把未知比率补0。原有8项包括明暗窄屏、独立授权、证据至记录、单层Drawer、平台管理及实际错误恢复。

## 外部准备与运行恢复

全新run `review-monitor-1797649057636` 的公开CLI准备累计354.081秒，含诊断和等待的墙钟476.107秒。不能声称默认240秒worker准备通过。原始步骤计时保存在忽略目录`review-prepared-run.json`；所有身份、授权、邀请、接受和社区创建均实际执行，token只在进程内存使用。没有复活已关闭的monitor-v3 run。

[恢复实测](review-runtime-restoration.json)：新run公开cleanup状态cleaned、close封存4个用户；中断run单独清理并封存4个用户。公开browsers-clean成功，Playwright自身关闭上下文和浏览器。公开DevHub down返回stopped true；registry已无本checkout运行，4321及12159–12180均无监听。primary前后status与URL完全一致；env从未修改，全部字节SHA256前后一致。截图、日志及已登记独立数据库按任务规则保留，未push或删除worktree。
