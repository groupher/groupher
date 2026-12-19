# Groupher Monitor V3 本地交付报告

> 本文保留首次交付的历史证据。后续11项Review修复与新鲜3583项完整回归已通过，最新证据和本地提交见[Review修复记录](review-fixes.md)。

状态：全部BE/FE本地实现与验收通过；运行已恢复。生产部署、push、PR和合并未执行。

## 1. Worktree、分支与基线

- Worktree：`/Users/xieyiming/.codex/worktrees/monitor-v3/groupher`
- 分支：`dude/monitor-v3`
- 创建时最新origin/dev：`79f8b1efa5803d15d5ddcb1c329039c126101ff5`。
- 主工作区只读取设计和状态；其领先远端1个无关提交未带入。私有Node26.15.1/pnpm12.25.1，未替换系统工具链。
- 数据库均为本任务已登记dev/test，未改生产库或其他checkout库。

## 2. 本地提交

以下15笔为功能/验证提交；最后一笔交付文档提交的SHA在最终回复中给出。包含全部16笔的提交后实测清单保存在`.playwright/monitor-v3/final-git-status.json`。

| SHA       | 提交                                                                |
| --------- | ------------------------------------------------------------------- |
| aee5dec1d | chore(be): record Monitor V3 contracts and implementation baseline  |
| 98ab8eb15 | feat(be): validate API reservation identity and completion replay   |
| 0e68f8dc3 | refactor(be): migrate Observer naming and identities to Monitor     |
| f07489abd | chore(be): record Monitor naming acceptance checkpoint              |
| 9eb26c9e4 | feat(be): capture trusted API execution and collection facts        |
| b7a5deca7 | feat(be): add scoped API record details and stable pagination       |
| 6865e4e6b | chore(fe): capture managed browser acceptance snapshots             |
| 4856e0100 | refactor(be): stabilize managed hub alias lifecycle                 |
| c7cf23136 | feat(be): verify MCP producer delivery independently                |
| 1965fd7db | chore(be): verify cache expiry without scheduler timing assumptions |
| a5c0aa4c1 | feat(be): add Monitor metrics and revision-safe source findings     |
| 33ecadb01 | chore(be): bound OAuth fixture startup and cancellation cleanup     |
| 32e5e5364 | feat(be): add managed Monitor acceptance tooling and fixtures       |
| 4aeeec8f1 | chore(be): verify MCP delivery and disabled producer coverage       |
| 4a51f3008 | feat(fe): connect Monitor overview and source record workflows      |

## 3. BE/FE批次状态

| 批次   | 结果                                                     |
| ------ | -------------------------------------------------------- |
| BE-01  | 基线及三来源字段/身份/数据资格合同通过。                 |
| BE-02  | 全量命名、A升级/往返/备份恢复及授权/任务对账通过。       |
| BE-03  | 采集、计量、可信归属、执行结果及故障隔离通过。           |
| BE-04  | 请求/决定、关联、独立授权、分页与快照通过。              |
| BE-05  | 原始样本P95、趋势桶、分阶段比率及未知资格通过。          |
| BE-06A | 共享生命周期、完整修订基线、Attempt顺序与主动期限通过。  |
| BE-06B | 四类API规则、连续触发/恢复、证据与有界组通过。           |
| BE-07  | 三来源独立Summary/Groups及Collector/Producer健康通过。   |
| BE-08  | 权限、B恢复、规模SQL及最终3560项完整回归通过。           |
| FE-01  | 三实际原型、同尺寸AssetsHub对照和Agent自主设计评审通过。 |
| FE-02  | 独立菜单/四页面/共享能力及平台MCP接入通过。              |
| FE-03  | 原生8/8、实际处置/双快照失效、最终视觉与基本交互通过。   |

## 4. 25项审查逐条证据

| 编号  | 本地结论 | 逐条证据                                                                                                                             |
| ----- | -------- | ------------------------------------------------------------------------------------------------------------------------------------ |
| 01    | 通过     | 真实Plug100次含10失败→Stats10/100，覆盖不可靠不输出比率。[指标](api-metrics.md)、[回放](plug-stats-replay.md)。                      |
| 02    | 通过     | 空候选、消失组和不足样本保持；只有显式恢复消退。[生命周期](lifecycle.md)。                                                           |
| 03    | 通过     | 95允许/5拒绝与900凭据拒绝按阶段独立，分母不混合。[采集](api-collection.md)。                                                         |
| 04    | 通过     | API/Logs独立故障出口及真实MCP投递失败/恢复，工具结果不变，Summary不可用。[机器证据](mcp-delivery-replay.json)。                      |
| 05    | 通过     | 完整total/Groups独立于preview；真实Earlier0空态、Unknown1展开/收起，后端正向全量组夹具。[前端](frontend.md)。                        |
| 06    | 通过     | active、人工status/version、判断资格分开；真实Ignored→复发重开→Resolved保留检测维度。[前端](frontend.md)、[生命周期](lifecycle.md)。 |
| 07    | 通过     | 四规则最低样本、真实分母、连续触发/恢复、稳定组及冷却。[检测器](api-detectors.md)。                                                  |
| 08    | 通过     | 快照换代与证据留存分开；真实旧Evidence及列表游标拒绝，UI回首页恢复；过期显示另有组件回归。[前端](frontend.md)。                      |
| 09    | 通过     | 历史数据不虚构完成/执行，B原列指纹保持。[字段](data-contracts.md)、[B](be08-migration-rehearsal.md)。                                |
| 10    | 通过     | 命名保留真实环境身份，生产缺配置拒绝兜底。[命名](naming-plan.md)。                                                                   |
| 11    | 通过     | A恢复与B消失/不足独立；任务完成与样本资格分开。[生命周期](lifecycle.md)。                                                            |
| 12    | 通过     | 预留故障拒绝，诊断故障不改响应，保留未完成及当月计量依据。[持久化](api-persistence.md)。                                             |
| 13    | 通过     | Summary运行窗口不裁剪当前active，运行与最后确认分开。[摘要](lifecycle.md)、[前端](frontend.md)。                                     |
| 14    | 通过     | 真实HTTP200部分失败、3根3决定、长ID与单层返回焦点。[回放](plug-stats-replay.md)、[前端](frontend.md)。                               |
| 15    | 通过     | 三来源共享页面能力、独立授权与选集；实际平台API-only及MCP管理。[前端](frontend.md)。                                                 |
| 补充1 | 通过     | 失败只写Attempt，同窗重试、旧失败不能倒退成功。[生命周期](lifecycle.md)。                                                            |
| 补充2 | 通过     | 完整窗口前组基线恢复；已恢复/消失组修订反转。[生命周期](lifecycle.md)。                                                              |
| 补充3 | 通过     | 两社区、平台、单来源隔离；未知目标仅传播资格时间，不泄漏全局数量。[健康](source-health.md)。                                         |
| P1-01 | 通过     | 同窗贡献唯一，反转撤销，新版本重新累计。[生命周期](lifecycle.md)。                                                                   |
| P1-02 | 通过     | MCP普通检测与ReleaseReview共用生命周期，处置/主证据/复发快照分离。[生命周期](lifecycle.md)。                                         |
| P1-03 | 通过     | 双连接顺序/回滚/超期；真实等锁跨deadline先红后绿10项。[生命周期](lifecycle.md)。                                                     |
| P2-01 | 通过     | 多根字段只算一次请求/耗时，决定独立。[采集](api-collection.md)。                                                                     |
| P2-02 | 通过     | 迟提交、补写与集合改变使游标失效；真实UI恢复。[读取](api-reading.md)、[前端](frontend.md)。                                          |
| P2-03 | 通过     | 独立A/B从原备份升级、受保护down、真实恢复对账。[A](naming-plan.md)、[B](be08-migration-rehearsal.md)。                               |
| P2-04 | 通过     | AssetsHub同尺寸对照、三个真实原型、双语明暗/窄屏及迭代均经授权Agent亲检，不声称用户亲自确认。[前端](frontend.md)。                   |

## 5. 三个最新补充细节

| 补充要求                   | 实际回归                                                                                                                                                                                                                                       |
| -------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 修订恢复窗口前完整分组集合 | 首次恢复后重新hit、insufficient、消失以及新组撤销，均恢复完整基线与可信证据；MCP本次recurrence也能在同until晚cutoff补正常样本后撤回                                                                                                            |
| 发布主动核验Attempt与期限  | identity/status/deadline/窗口/cutoff/version/成功进度均检查；未清理超期不能发布。另新增真实锁等待：旧代码LifecyclePersistence **7/8**检出过期仍applied；now移到state获锁后，Persistence8+Attempt2共**10/10**通过1.9秒，进度/ledger/Finding不变 |
| API原型代表性数据          | 实际seed经GraphQL展示HTTP200/PARTIAL_FAILED、多根字段、三条决定、125字符Request ID与可展开关联；三个原型截图见第10项。组件/领域证据与最终原生交互结果分别报告                                                                                  |

锁等待通过`pg_blocking_pids`证明真实阻塞，持锁更新已过期期限后释放；没有靠清理先置expired、长sleep或抬timeout避开边界。

## 6. Observer旧名扫描

最终active-domain正则10条均为允许残留：2条在`identity-fixture.exs`刻意构造升级前`GroupherServer.Observer.Rehearsal`验证Oban迁移；8条在CMS `mutation_lock.ex`为通用事务测量`@observer_key`，非监控领域。宽泛raw156条含原生/browser/TanStack Observer，不盲替换。公开`httpRequestId`为0；Logs公开requestId，内部可信Logger metadata保留http_request_id并显式映射。

历史migration/设计保留原语义，未建立旧schema/接口/权限/环境兜底或双写。字段与例外见[data-contracts](data-contracts.md)、[索引](review-evidence-index.md)。

## 7. 两阶段迁移、回退与真实恢复

| 演练            | 实际结果                                                                                                                                                                                                                                                                                                                                                                          |
| --------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| A：命名阶段     | 原备份869迁移、11张Observer表→阶段目标882迁移、12张Monitor表。原列/行数/指纹、权限与任务身份对账；原地往返schema及66个对象OID、12类稳定记录身份保持。真实再次恢复原备份，869及11表原指纹一致，末次恢复5.22秒。见[A记录](naming-plan.md)                                                                                                                                           |
| B：最终独立副本 | 从同一不可变原始dump恢复，**未从已升级dev复制**；18条最终增量→887。原11表全部原列/行数/指纹保留，仅反向规范既定source值及Logs列名转换。真实down8条后在历史170006不可逆保护处停止，剩879；未修改保护或伪造down869。公开重建后从原dump真实恢复，2.548秒，迁移版本列表精确869、原11表指纹完全一致。见[B记录](be08-migration-rehearsal.md)、[机器证据](be08-migration-rehearsal.json) |
| 最终空库准入    | 仅再次公开重建本任务test，完整887迁移29.339秒，版本逐项匹配全部文件，12张Monitor表全0行，交给主代理全套回归。失败归因需要时又按授权重建fresh目标；未重置dev或其他环境                                                                                                                                                                                                             |

不可变备份SHA256：`609e6a8c3ae464df354a8907c8959f1fbdaef5e68e49ca2cbe3b643a86e659b8`。备份、restore list及含身份claim的私有文件不提交；可提交JSON仅含结构、计数与指纹。历史迁移禁止原地回退时，真实备份恢复是已执行的恢复路线。

## 8. 验证结果

| 验证           | 实际结果                                                                                                                                                                    |
| -------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 最终完整后端   | **3560 passed，0 failures，1326.9秒**；45原有skipped、56原有excluded。公开重建完整test887后执行，原PublicCache251先原样聚焦1/1，1.4秒。                                     |
| OAuth          | 本轮Node链路12993ms、status0；保留原60s，取消清理实测通过。                                                                                                                 |
| MCP            | 10文件50/50；生产源码TSC通过，测试文件按原配置不纳入TSC。真实受管三阶段严格通过，见[mcp-delivery-replay.json](mcp-delivery-replay.json)。                                   |
| 前端           | 10文件38/38；午夜专项5/5；分组/折叠9/9；Clipboard2/2，独立批次不相加冒充同一suite。                                                                                         |
| 浏览器         | 正式8/8，3.6分钟；额外平台合法Reopen/Resolve及双旧快照拒绝1/1，58.6秒。                                                                                                     |
| 构建/类型/lint | Dash生产client/SSR构建通过；后续仅午夜/CSS/空态小改以类型、针对测试和真实截图验证；Core/Dash/DevHub类型及相关lint通过。lint仍有ref/非交互元素事件warning，未声称零warning。 |
| 静态           | docs:check及相关Context/Resolver/返回形状/超时边界/命名/fixture检查通过；最终文档测试11/11及coverage通过。                                                                  |

完整日志和失败修复过程见[backend-regression.md](backend-regression.md)、[frontend.md](frontend.md)、[source-health.md](source-health.md)。中途失败不删除：先后修复workerd全局初始化、fixture、缓存调度假设、锁等待过期与UI真实缺口，未提高timeout、增加skip、删除断言或放宽权限。

## 9. SQL数量、耗时、计划及优化

| 真实入口与规模                                 | 实测结果                                                                                         | 证据/限制                                                                                                                                                                                                     |
| ---------------------------------------------- | ------------------------------------------------------------------------------------------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| API GraphQL分页，100k总行/50k匹配，返回25，5轮 | 中位1096.228→132.438ms；每轮7 SQL不变，其中范围内记录SQL3条                                      | 两seed原生record hash聚合替代逐行SHA后排序；既有索引，无新增索引。独立ANALYZE样本398.799→188.123ms，临时文件699/701 blocks→无；不能把独立计划时间相加当端到端耗时。[完整计划JSON](api-query-performance.json) |
| API100k完整Stats                               | 汇总593.799ms/4 SQL，DB546.123ms；汇总+2桶1267.407ms/5 SQL，DB1254.172ms                         | 真正Stats入口含快照/覆盖/聚合复核，历史合成请求明确coverage_started_late，未假装生产完整覆盖。[规模证据](plug-stats-replay.md)                                                                                |
| API100k完整refs与detected snapshots发布        | 连续三窗约1.731/8.577/20.486秒；Finding14,020,904B，baseline15,759,452B；Evidence50条JSON49,819B | 受控规则覆盖；未截断分母/证据。约14MB/15.8MB与20.5秒是已测容量成本，非生产预算达标声明                                                                                                                        |
| Logs Summary领域入口                           | 4 SQL，端到端1.347ms；单条聚合返回三级别分布                                                     | 小fixture测量，不代表生产p95；[生命周期/摘要](lifecycle.md)、[健康](source-health.md)                                                                                                                         |
| 真实Plug100次含10失败                          | Stats10/100；同一耗时样本API/MCP连续P95一致；SQL职责有实测日志                                   | 口径验证，不将HTTP200推作业务成功，不将三根字段当三请求                                                                                                                                                       |

没有为了假设未来规模引入数据仓库或预聚合替代事实查询。四规则分组受真实注册表限制；生产校准及容量预算见第13项。

## 10. 三原型和四页截图

截图均为真实渲染并已亲检，保存在任务`.playwright/monitor-v3/`，未提交到根目录。

| 视图       | 截图                                                                                                                                                                    |
| ---------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 成熟页对照 | [AssetsHub 1440](../../../../.playwright/monitor-v3/fe-assets-baseline-1440.png)                                                                                        |
| Logs原型   | [英文浅色1440](../../../../.playwright/monitor-v3/fe-logs-final-en-light-desktop.png)                                                                                   |
| MCP原型    | [英文浅色1440](../../../../.playwright/monitor-v3/fe-mcp-final-en-light-1440.png)                                                                                       |
| API原型    | [部分失败/三决定](../../../../.playwright/monitor-v3/fe-api-reviewed-desktop.png)、[最终证据长ID](../../../../.playwright/monitor-v3/fe-api-evidence-wrapped-final.png) |
| Overview   | [中文暗色390](../../../../.playwright/monitor-v3/fe-overview-final-zh-dark-narrow.png)                                                                                  |
| Logs       | [中文暗色390](../../../../.playwright/monitor-v3/fe-logs-final-zh-dark-narrow.png)                                                                                      |
| MCP        | [中文暗色390](../../../../.playwright/monitor-v3/fe-mcp-reviewed-zh-dark-narrow.png)                                                                                    |
| API        | [中文暗色390](../../../../.playwright/monitor-v3/fe-api-reviewed-zh-dark-narrow.png)                                                                                    |

这是用户明确授权的Agent自主设计评审，不表示用户亲自确认。最终Earlier0/Unknown1空态及折叠截图、API自然问题钻取、长ID改正记录见[frontend.md](frontend.md)。

## 11. 真实浏览器行为与权限

- 原生8ID全部通过：Overview/来源与社区隔离、API3决定/单层Back焦点/URL重载、Logs/MCP Evidence→Record、无权/平台API-only、四页390无溢出、单API Summary网络abort后真实重试且Logs/MCP保留。
- 真实API两个Cron窗口hits1→2且active；Finding→Evidence→Record→返回通过，未强制API coverage。
- 平台历史IGNORED/version3保留，审阅真实recurrence后合法Reopen/version4，再Resolve/version5；旧实际Evidence token与实际endCursor均拒绝，UI Retry回首页。
- Earlier真实0、Unknown真实1；不能把空Earlier冒称有历史成员。loading/error不伪造0。跨午夜默认日刷新并清旧上下文，显式历史日保持。
- 结构化原生报告`.playwright/monitor-v3/scenarios-native-final-2/e2e/report.json`；完整操作、角色及截图见[前端证据](frontend.md)。

## 12. 运行环境恢复

[runtime-restoration.json](runtime-restoration.json)记录实测：secondary恢复初始stopped，4321及12159–12180无监听；本run browser清理成功、公开close封存7个用户；临时Phoenix配置字节复原，MCP配置原不存在、最终仍不存在；primary服务状态与URL前后相同。

首次全服务down超出原CLI确认预算，其后PID与端口已退出；按公开up安全回收过期run，再对无应用Hub公开down成功。未提高退出预算、强删共享锁或操作其他环境。原生冷次409也已保留；同原1500ms九required aliases四轮全过及公开url通过后，正式8项全过。保留本worktree、已迁移独立dev/test、私有备份和正常留存监控历史。

## 13. 生产事项与真实限制

约定的核心本地工作无未完成阻塞。未生产部署或切流、push、PR或合并。

- 四规则为controlled-local-v1受控参数，尚待真实生产流量校准。
- 生产Collector/多Worker拓扑须另行声明与核验；未知覆盖保持unavailable，不从单isolate推导全环境。
- 100k完整证据约14MB、基线约15.8MB及20.5秒发布成本已披露，未宣称生产容量/时延严格预算达标。
- Earlier历史正向成员数据本库没有；后端/组件正向夹具与真实Earlier0/Unknown1各自报告。
- 私有dump、会话/服务/OAuth token不进入提交；MCP安全JSON仅白名单状态/时间/计数与撤销结果。

## 14. 最终Git状态

功能与验收共15笔提交，本文归档形成第16笔。最后一次提交后实测HEAD、全部16笔清单及`git status --short`保存于`.playwright/monitor-v3/final-git-status.json`，最终回复给出实际结果；未取得空工作区不会完成目标。忽略的截图、备份和日志按授权保留，未删除worktree。
