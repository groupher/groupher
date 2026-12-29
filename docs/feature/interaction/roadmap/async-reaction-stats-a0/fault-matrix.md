# A0 故障验证登记

隔离原型通过不能代替真实领域入口。全部场景仍需 A8 全链路验收；下表不表示后续实现已完成。

状态按主方案 F01～F24 的完整条件判定。“部分验证”表示已执行 A0 子场景，但不能据此宣布整个编号通过；预算失败属于已取得的负面证据。后续批次只登记责任，不要求本次提前实现。

| 编号 | 当前状态 | 本次证据或缺口 | 后续责任 |
| --- | --- | --- | --- |
| F01 | 部分验证 | 真实 GraphQL 持发布锁仍可提交；实际 Oban Stats Worker kill 后回滚并同 job 自动重试，旧租约接管协议仍待完整领域覆盖 | A3.2、A4.1 |
| F02 | 部分验证 | Outbox 协议测试中，过期租约被更高 token 接管后拒绝旧 Worker 确认；真实领域接管待补 | A3.2、A4.1 |
| F03 | 部分验证（已修复接线） | 原缺陷保留证据；真实 Stats/Preview Failed/重投及精确 100 中 1 坏、99 正常已测；坏项追加五次不解除，普通项后续写入继续；百万热点与故障组合未覆盖 | A3.2、A6.4 |
| F04 | 部分验证 | 真实赞后即撤同批，Stats/Bitmap=0、Preview pending 清除、Analysis adds=1/removes=1/net=0；成就与通知留后续领域验收 | A4.1、A4.2、A6.1、A6.4 |
| F05 | 未验证 | 永久删除及外部清理 | A6.1、A6.3、A6.4、A7 |
| F06 | 未验证 | 账号注销与积压 | A6.1、A6.4、A7 |
| F07 | 后续批次 | 客户端私人状态乱序 | A5 |
| F08 | 后续批次 | 账号隔离 | A5 |
| F09 | 部分验证 | Analysis 自动恢复器 kill 后重启，跨 720 小时分段推进，持续今天输入时修正早期迟到事件；1 万条全程输入恢复、七条事件实际冲突退避已测；正式来源与持续冲突份额待补 | A0.4-c、A6.2 |
| F10 | 部分验证 | 真实 G4 来源未交接、原子回滚及相同身份内容冲突均保持 partial/null；已入账但未聚合仍 partial；正式产品订阅留 A6.2 | A0.4-c、A6.2 |
| F11 | 后续批次 | 外部 Search 版本与缓存回填；物理删除后的远端版本保护仍未实测 | A4.1、A4.2、A6.3、A7 |
| F12 | 部分验证 | 六轮在线重建持凭证锁期间完成 18 次真实 GraphQL 加撤；各轮 Bitmap/Count 一致，停写后与 Fact=0 对账；后续生产入口验收另行执行 | A0.4-a、A4.1 |
| F13 | 部分验证 | 真实领域百万热点与普通目标混合已测：轮转排空、就绪表超限；普通目标达到 Stats/DTO Preview，严格可见性预算与稳定重复待补 | A0.4-b、A3.2、A4.3 |
| F14 | 部分验证；当前恢复预算失败 | 百万就绪表超限后无新输入自动恢复；300秒r3修正响应回收后133395次变化、停写1.824ms结清、独立集合匹配；一小时72万逻辑来源在120秒未结清，8万来源及500Todo仍待处理，普通读原始样本保留；不改预算重跑至绿 | A0.4-b、A4.3 |
| F15 | 部分验证 | 真实来源、Stats/Preview 已测：Failed 保留、旧代次清理拒绝、清理先行时重投等待且新输入保留；其他消费者交接未覆盖 | A0.4-b、A3.2 |
| F16 | 部分验证 | 旧计算代次被拒；cutoff 后新写不阻塞；真实入口待补 | A0.4-c、A6.2 |
| F17 | 后续批次 | 注销范围重建与身份清理 | A7 |
| F18 | 部分验证 | 协议原型领取后追加仅确认捕获 G，余量保留可领取；真实 Preview 持锁期间追加已测：新 GraphQL 提交、Dispatcher 等待、G1 后仍有 G2，末次自动结清且无变化不增内容版本 | A3.2、A4.2 |
| F19 | 后续批次 | Binding 历史归属与当前授权 | A6.1 |
| F20 | 部分验证 | 实验 Receipt 重放先于过载检查、新认领过载回滚；不是生产 Receipt 验收 | A2 |
| F21 | 部分验证 | 删除 Stats 后凭独立发布行提升 revision 并重建；尚缺 GraphQL 缓存接收验证 | A0.4-a、A4.1 |
| F22 | 后续批次 | 注销与 Analysis 双连接锁顺序 | A6.1 |
| F23 | 后续批次 | 私人补读落后公开版本 | A5 |
| F24 | 后续批次 | 相同人数成员替换与远端旧请求；未用本地协议通过替代远端验收 | A4.1、A4.2、A6.3、A7 |

Stats 测试入口：`backend/api/test/performance/interaction_a0/stats_test.exs`；协议及矩阵结果见 [Stats 实验](04a-stats.md)。

本表部分验证的对应结果：[Outbox 自主 Flush](evidence/outbox-auto-flush.json)、[Outbox 查询计划](evidence/outbox-auto-plans.json)、[Analysis 自动恢复](evidence/analysis-auto-result.json)、[真实 Stats 缺行修复](evidence/real-stats-loss-repair.json)。以各证据的源码快照为准；正在编写、排队或尚未结束的测试不计入通过。

## 按场景回查证据

以下结果必须连同 JSON 中的 `artifacts`、`log`、`sources` 或 `source_manifest` 回查。旧源码快照对应旧执行，不要求与后来接线的当前源码逐字相同；禁止将旧轮结果当作当前全部回归通过。

| 场景 | 证据入口 | 已执行范围与保留限制 |
| --- | --- | --- |
| F01、F02 | [实际发布互斥](evidence/real-publication-lock.json)、[真实 Worker 崩溃](evidence/domain-recovery-result.json)、[Outbox 原型](04b-outbox.md) | 实际发布锁/崩溃恢复与租约 token 原型分开；实际领域租约到期中发布未完整验证 |
| F03 | [100 目标](evidence/domain-hundred-result.json)、[领域失败及重投](evidence/consumer-progress-result.json) | 一坏 99 好及坏项持续追加成立；不是全部消费者的故障组合 |
| F04、F10、F12 | [真实来源交接与六轮重建](evidence/analysis-real-source-cutoff-result.json) | 真实 GraphQL、Fact、Stats 与 Analysis 原型；没有替代成就/通知验收 |
| F09、F16 | [恢复重启](evidence/analysis-auto-result.json)、[全程输入小夹具](evidence/analysis-small-continuous-result.json)、[真实冲突退避](evidence/analysis-backoff-result.json) | 分段恢复、代次冲突与首次计算失效已执行；输入量不同的策略不能据耗时直接排名 |
| F13 | [百万两候选与补充恢复](evidence/fairness-domain-million-result.json) | 原成对测试 0/1 通过：轮转结清、就绪表超限。普通目标发布时间戳不能替代独立严格可见性上界 |
| F14 | [修正后 300 秒](evidence/sustainable-corrected-result.json)、[逻辑一小时恢复负面结果](evidence/outage-recovery-result.json) | 300 秒加撤通过仅覆盖有界 Fact 集合；72 万传输来源中仅 73 次真实业务变化，恢复超预算，不能声称已承受一小时业务流量 |
| F15 | [在线清理与重投](evidence/retirement-result.json) | 实际互相等待及新输入保留；仅 Stats/Preview，不授予其他消费者清理许可 |
| F18 | [实际领取中追加](evidence/domain-recovery-result.json) | 捕获 G1 后追加 G2、末次自动结清，内容未变不增加内容版本 |
| F20 | [Stats 协议测试](04a-stats.md) | `stats_test.exs` 的 rollback/replay/conflict/overload 是协议级覆盖；断网恢复及生产 Receipt 全语义仍归 A2 |
| F21 | [真实 Stats 丢行修复](evidence/real-stats-loss-repair.json) | 拒绝伪零并提升发布高水位；未验收浏览器缓存接收 |
| F05～F08、F11、F17、F19、F22～F24 | [冻结合同](03-contracts.md) | 后续领域/前端/远端验收映射；合同定义本身不算运行证据 |

原始证据路径与重跑限制见 [复现索引](reproduction-index.md)。
