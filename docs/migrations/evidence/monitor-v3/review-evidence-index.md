# Monitor V3 25项审查证据索引

> 本文保留首次交付的历史证据。后续11项Review修复与新鲜3583项完整回归已通过，最新证据和本地提交见[Review修复记录](review-fixes.md)。

状态：25项本地验收通过；生产验证保持独立。失败及修复过程见各证据文档，不将独立专项相加冒充完整suite。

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

完整后端3560 passed/0 failures；正式原生8/8，补充处置1/1；MCP真实三阶段通过。Earlier真实无成员，Unknown为1，不能声称验证了有成员的Earlier历史组。所有执行与限制见[交付报告](delivery.md)。
