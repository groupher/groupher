# A0 交付逐项核验

状态：实验观测和最终决策已完成，最终交付检查与通知结果分别以[交付凭证](evidence/final-delivery-validation.json)和[review通知](evidence/review-delivery.json)为准。此表按原始任务核验，不以负面结果缩减范围；实验完成与预算通过分别判断，最终不建议进入A1。

## 环境与执行边界

| 原始要求 | 当前证据 | 判定 |
| --- | --- | --- |
| 独立worktree、dev基准、分支、关联会话 | [预检](evidence/preflight.json)、[环境](01-baseline.md)及已登记checkout | 已登记；主工作树保留原状 |
| 最新五份施工文档、19批次/24故障/6组 | 预检哈希、复制的主方案及本目录故障/对照登记 | 已核对；不以旧方案替代 |
| 隔离依赖及测试库、不切换共享运行目录 | 环境记录、每个窗口manifest的database/root/reset log | 已执行；无开发/生产库实验 |
| 实验独立，不进入A1，不push/PR | 显式require的实验路径、当前Git变更及交付边界 | 最终Git范围检查登记于交付凭证；持续保持该边界 |

## A0.1～A0.5

| 要求 | 权威证据入口 | 当前判定与范围 |
| --- | --- | --- |
| 两个历史SHA、祖先及非SQL差异 | [基准](01-baseline.md)、[完整差异](evidence/historical-diff.stat) | 已核对；版本差值不能全归因于SQL |
| 环境、数据、身份、Gate、Receipt、选集、供给、预热、并发与窗口 | 基准、每窗manifest、P3/P4源快照 | 已固定；准备策略差异单列 |
| 热点/分散/普通读叠加、三个并发、三轮交错 | [六组报告](05-comparison.md)、[当前汇总](evidence/comparison-matrix-current.json) | 162窗全部完成；九个单元各18窗，三轮交错；43窗原版后台失败原样保留 |
| 同人加撤、低频千目标、暂停/恢复 | [Stats](04a-stats.md)、[持续输入](evidence/sustainable-corrected-result.json)、[恢复](evidence/outage-recovery-result.json) | 实验已执行；当前恢复120秒预算失败 |
| 先基线后冻结预算，不能事后放宽 | [预算](budget.md)、decision-budget-v1哈希、历史完整单元 | 已登记，阈值未调整 |
| A0.2全类入口、读取消费者及SQL/事务/锁/归属 | [180文件清单](02-entry-inventory.md)、模型元数据、实际catalog、原生SQL样本 | 清单已交付；源码推断与实测分开，未宣称全入口均实测 |
| A0.3具体结构/唯一键/步骤/锁序/并发/失败 | [合同](03-contracts.md)、[冻结v1](evidence/contract-freeze-v1.json) | 目标合同冻结；不是生产实现完成或A1批准 |
| A0.4-a所有协议与七批量大小、非满批 | [Stats逐项核对](04a-stats.md)、210发布样本、真实Fact/锁/修复 | 已取得原型证据；最终CHECK须Bitmap/Count同语句，早期12SQL不是最终DDL成本 |
| A0.4-b真实Oban、两调度候选、百万/普通、公平恢复与失败隔离 | [Outbox逐项核对](04b-outbox.md)、百万原始失败及恢复、Worker崩溃、Failed/generation、清理重投 | 已执行原型；ready候选超限，严格百万3秒可见性未证明；不为通过重造百万夹具 |
| A0.4-c小时/日周检查点、迟到/冲突/有界修正、长期归档、暂停逻辑小时+今天输入 | [Analysis逐项核对](04c-analysis.md)、真实来源交接、10k持续输入、退避及物理归档 | 已取得独立结论；逻辑小时非实际等待一小时，非全部产品订阅；同结构归档增加物理空间 |
| G1～G4同代码逐步开启，G0完整实现 | 六组分组、运行时源冻结和manifest | 已核对边界；G1没有排空，G2受控排空，G4不是全消费者 |
| 同环境交错至少三组有效对照 | P3热点三档各18窗；P4分散及普通读各三档各18窗 | 162窗完成；有效前台、后台失败和预算是否通过分别登记 |

## 指标、正确性与决策

| 要求 | 当前证据及判定 |
| --- | --- |
| 前台吞吐、p50/p95/p99、checkout、错误/未知/超时 | 各窗真实请求/Receipt/Fact核验及summary；分位数包含全部已发送并完成请求，另报尾部与窗口内有效数 |
| SQL/执行/事务/锁等待与持锁 | 原生SQL样本、详细成本与真实锁探针；Ecto query_time不是纯服务端时间，未测得精确锁时长为null |
| 后台消费、合批、最老等待、斜率、追平、失败及普通目标 | 单独批量/公平/持续/恢复实验和窗内初末积压；不同原型的数据不冒充当前FIFO逐批全量遥测 |
| 对其他普通读取影响 | P4 c4读p99失败，c12相对两个控制的读p95/p99三对均在预算内，c24第三对读p95相对两个控制均失败。恢复读取探针不能替代正式矩阵 |
| 前台+派发+消费+调度+清理全成本 | 当前G4三种千次形态完成，SQL/CPU/修改行/物理字节已报；原版冷/混合超限，整体成本比例预算不可判通过 |
| WAL、CPU、连接占用、存储与缺测说明 | CPU仅匹配测试库backend；共享WAL不作精确归因；完整连接占用与精确锁时长null；物理增量含死元组/空闲页，非稳定留存 |
| F01～F24，A0实际入口验证及后续映射 | [故障矩阵](fault-matrix.md)、[审计索引](evidence/fault-requirement-audit.json)；已验证/部分/后续分列，模拟器不代替产品验收 |
| 九个最终问题及是否A1 | 六组报告顶部已汇总最终九问；最终不建议A1，完整162窗和独立实验支持该决定，负面结果无需修到绿色才可结案 |
| 九份报告、脚本、夹具、运行命令与原始索引 | [总览](README.md)、[复现索引](reproduction-index.md)；大型原始数据留.playwright，不纳入Markdown或数据库文件交付 |
| 完成后通知指定review会话并停止 | 实际发送状态见[通知凭证](evidence/review-delivery.json)；只在最终检查通过后发送，不进入A1 |

## 冻结文档中的历史状态说明

为保留v1冻结字节及哈希，本次未改写02/03中早期形成的记录。它们的当前闭合位置如下；旧的“待核对”不能继续解释成缺少后文已经取得的证据。

| 冻结文档的早期表述 | 当前闭合位置 |
| --- | --- |
| 02前段“异步字段合同待冻结” | 03开头及contract-freeze-v1.json，目标合同已冻结 |
| 收藏沿CollectFolders、Binding历史、删除级联仍待闭合 | 02后文收藏/身份/Binding/永久删除表及各entry-review证据；实际当前缺陷单列，非承诺A0实现生产删除 |
| 数据库触发器仅迁移源码、尚待catalog | interaction-catalog-v2.json实际15表/347FK/72应用触发器；与180文件源码清单分开 |
| Worker订阅尚待逐一核查 | 02后文领域所有权核对、03具体目标类型/动作订阅矩阵 |
| 03中段“日/周周期未冻结” | 03后段选择168小时设计基线，并说明没有生产参数全部通过的结论 |

独立只读复核确认02/03及21份冻结证据的23个SHA匹配，180个候选源码SHA匹配。180条候选的measured_lock_hold_us均为null；真实锁探针和原生SQL样本另外引用，不能把这些样本外推为所有入口的精确持锁实测。

## 最终核验清单

| 核验 | 结果与复核入口 |
| --- | --- |
| 162窗齐全与共同方法校验 | `summarize-matrix.py --require-complete`成功；九个单元各18窗，负面后台及P3准备失败保留 |
| 原始采样重算 | [matrix-raw-validation.json](evidence/matrix-raw-validation.json)：162窗临时目录重算与既有摘要语义全部匹配，吞吐独立重算 |
| 关键原始文件 | [artifact-integrity-final.json](evidence/artifact-integrity-final.json)：26份结果内89个原始文件、30188699字节全部SHA匹配，含大型文件 |
| 冻结合同与入口源码 | 23份冻结文件与180份候选源码再次核对；实际结果登记于[交付凭证](evidence/final-delivery-validation.json) |
| 复现边界 | [replay-boundary-validation.json](evidence/replay-boundary-validation.json)：运行时拒绝、矩阵退出后正向通过；不访问数据库、不触发新实验 |
| 文档、Git及生产边界 | 最终`pnpm docs:check`、`git diff --check`、变更范围与源哈希记录于交付凭证；没有生产路径接入或提前A1 |
| review交付与停止 | [review-delivery.json](evidence/review-delivery.json)记录实际工具接受结果；通知指定线程后停止，不等待额外阶段或开展新实验 |

最终核验凭证保留命令、检查时间与实际结果；通知未成功前不会把notified标为true。所有缺失成本、部分验证、A1及后续批次责任继续明确保留。
