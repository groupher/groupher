# TestGraph 本地验证

从仓库根目录运行。沿用现有后端测试库和工作树要求，CLI 不依赖 Dev Hub。

- `pnpm verify:affected --backend --testgraph` 使用现有范围。原生 stale 由 Mix 选择和执行，记录失败提示，不强制全量发现。
- `pnpm verify:affected --backend --full --testgraph` 执行完整后端验证。上次同环境的失败、改动测试和具有同路径的源文件对应测试优先。其余文件独立执行，前一批失败也继续。各批不重叠。
- 去掉 `--testgraph` 即关闭。CI 沿用原生入口。

[入口](../verify-affected.mjs) 调用[本地执行器](daily.mjs)。首次全量通过 Mix dry-run 和 [ExUnit 事件](formatter.exs) 发现身份，保留排除和跳过项。[发现缓存](archive.mjs) 校验工具版本、环境、命令、输入和清单。独立测试文件变化时重新发现对应文件，共享输入变化、删除、版本变化或缓存损坏时重建。没有完整依赖图时保留 `proof-graph`，由 [V3 Planner](../verification/testgraph.mjs) 冻结全量范围。缓存和历史只影响顺序。规划异常时执行原生全量，运行中发生漂移或身份不一致时不能签收。

每轮在 `.playwright/testgraph/<运行 ID>/` 保留原生事件和 `result.json`，成功规划的全量另有 `plan.json`。时间单位为毫秒，维护耗时包含发现。首次完整核销且成功才发布发现缓存，失败记录单独保存。当前文件级顺序不提供完整动态调用链或跨环境索引。全量计划同时登记到本树 V3 验证记录。使用输出的 `bind.verificationId` 和 `bind.attempt` 查询，勿与本地运行目录名混用。

回归入口为 `node --test scripts/testgraph/*.test.mjs scripts/verification/testgraph.test.mjs scripts/verify-affected*.test.mjs`。参见[调度与失效测试](daily.test.mjs)。

## Resolver 调用提示

当全量需要新建或刷新清单、三个目标源码均存在且没有待优先反馈的历史失败时，[现有采集器](../resolver-precision/trace/run.exs) 随对应批次采集 Widgets、AlertWall、Credentials。复用已有测试进程，不专门为追踪启动第二轮全量。热态复用或先前失败时跳过追踪。完整成功且[归属、计数与身份](relations.mjs)对账后才保存直接命中。变更相关的 Resolver 命中与直接修改的测试排在历史失败之后。局部更新仅替换已核对的文件。未归属和模糊调用不能作为排除测试的依据。只生成工作树本地提示，不发布共享基线。

## 只读查询与调度

- 在仓库根目录运行 `node scripts/testgraph/read.mjs active` 列出本树活动验证。用 `node scripts/testgraph/read.mjs <verificationId> <attempt> summary` 查看已登记的全量反馈，可将末项改为 `impact`、`diagnostics` 或大体积的 `full`。原生 stale 或发现回退没有冻结计划，查本地运行目录的结果。V3 发布失败会标明 `publication: unavailable`，不会重跑原生验证。
- Dev Hub 验证详情和已有四个 MCP 工具读取同一份证据。先用 `devhub_status` 找到运行，再用 `devhub_verification` 固定尝试并取首败，用 `devhub_impact` 按仓库相对测试路径查优先原因，用 `devhub_diagnostics` 加同会话的 `errorId` 看诊断。Hub 离线只允许显式历史读取。缺证据、过期和无权读取都不能触发重算。仅当布尔等式有一侧为字面量时将其作为预期值，其他情况只报告执行状态，不能据此推断断言值。
- 全量原生事件每约 10 秒和批末汇总。事件数包含跳过和排除项，区别于通过数和签收数。历史失败独立优先。两个文件合计不超过 12 项、只有一个非历史优先文件时采用单批，保留优先提示，批内按原生顺序执行。缺少依赖证明时绝不缩小范围。
- 后端 CI 仓库变量 `TESTGRAPH_SHADOW=true` 才启用。每个分片在原有步骤结束后独立执行 dry-run，以上一提交差异提供提示，上传仅含摘要标识的分片计划，保留 7 天。未复用本地档案，不从发现结果推断执行覆盖。影子步骤出错不影响原生结论。关闭或移除该变量即停用。
- 跨端回归用 `cd local/dev-hub && bun test test/testgraph.test.jsx`。不需启动服务。

## 跨模块消费者调查

在仓库根目录运行 `(cd backend/api && elixir ../../scripts/testgraph/consumers.exs GroupherServer.Monitor.Findings.ApiQuery)`，使用完整模块名。可追加多个完整模块名共享一次解析。只解析本地源码和测试，输出可能的直接调用、behaviour 回调、门面委托及 GraphQL 字段消费者。不启动应用。回归检查为 `elixir scripts/testgraph/consumers_test.exs`。

分别扫描基线与变更后的源码，把两次 consumers 文件并集加入原有必测合同，另行核对独立原生追踪。分析失败或归属不明时保留完整范围。该工具按完整模块、词法别名、函数名及元数解析，补充结构体构造、模式匹配和委托关系，回调展示一条可能路径，无法确定实际分派的实现。复杂别名、宏、跨进程调用及动态字符串仍可能漏识别。输出仅用于补充调查，未接入默认验证或策略签发。

## 正常本地验证的自动影子测量

日常 `--testgraph` 本地入口默认打开成本观测，CI 不启用。只随原定命令执行，不为采集追加验证。用 `TESTGRAPH_DEV_COST=0` 关闭自动预测、成本对账和默认三域采集。仅关闭三域探针可设置 `TESTGRAPH_DOMAIN_AUDIT=0`。若需要原有 Monitor 单域模式，可同时指定 `TESTGRAPH_MONITOR_AUDIT=1` 和 `TESTGRAPH_DOMAIN_AUDIT=0`。

1. 在发现及运行前，[自动规划](auto-shadow.mjs) 对 API 变更核对基线与当前输入。仅对缓存未命中的一侧批量分析七个目标模块，保留域内静态线索 rawFiles、目录合同、直接修改的测试和未知项。基线取此次验证的 baseCommit。基线、工具、归档或输入不可用时保留完整原生义务。无 API 修改时跳过静态扫描。独占写入本次运行目录的 `shadow.json`，不读取共享目录下的手工预测。
2. 原本就要执行的本地 `pnpm verify:affected --backend --full --testgraph` 在完整计划和目标可用时，随每个实际批次同时采集 Monitor 的 ApiQuery、Messaging 的 DeliveryWindow、DeliverySchedule、DeliveryAttempt 和 Interactions 的 Projection.Query、Projection.AsyncRead、DefaultViewerState。需要 Resolver 时共用一个会话。stale、发现批次及无完整计划时不启动三域探针。每批原始证据在 `batch-*-monitor.json`，汇总见 `monitor-audit.json` 的 batches[].domains。顶层 hits 只表示 Monitor。歧义、未归属、丢失、缺少安装目标及原生失败均不能签收。结构体模式可能不发生运行时函数调用，异步子进程的完整覆盖仍未知。
3. [独立对账](reconcile-shadow.mjs) 重读事前清单并核对摘要、工作树、工具版本、完整计划、批次、原生身份和状态。查看 `shadow-review.json` 中的 issues、各域 hitFiles、missedFiles（总候选外）、outsideDomainFiles（本域合同合并后仍缺失）及 outsideRawFiles（原始提示外）。动态缺失与静态未知均不授权排除。stale 只记录已执行范围，无事件不能证明零影响。采集或对账异常不会重跑、改变退出码或缩小正式覆盖。

## 本地开发成本收据

每次运行在 `.playwright/testgraph/<运行 ID>/dev-cost.json` 留存观测。采集只读 Mix 清单，保留前后摘要、工作树及工具输入、原生事件与退出码。发现缓存冷热与 Mix 清单是否存在分开判断。即使前后指纹连续也需要独立确认父版本、环境和缓存来源。

事后可执行 `node scripts/testgraph/review-cost.mjs 当前收据路径 本次运行的shadow.json路径 [前次收据路径]`。离线工具只读文件，不能补造事先冻结的预测。原生事件包含跳过和排除，必须另查身份和状态。清单完整性仍需独立审计。

`result.json` 的 times.total 包含成本与对账收据写入。dev-cost 和 shadow-review 的总时间截止成本收据生成前。times.shadow 已含扫描，维护已含读取和发现，批次已含启动和执行。首事件包含首个测试，suite 外时间包含清理，均不能当成纯启动耗时。探针启动、回收和收据核对只是局部成本。并发用例耗时不得相加估算墙钟。没有同输入、等价缓存与完整维护成本的独立配对时，额外开销、净收益和回本未知。

## 实际开发观察期

继续使用日常 `pnpm verify:affected --backend --testgraph`。只有原本就需要完整验证时才用 `--full`。原生 stale 仍由 Mix 决定范围，基线缺失可能扩大执行，不为采样单独启动。无需手工清单、服务或追加验证。

静态缓存位于 `.playwright/testgraph/shadow-cache/`，按基线与当前输入分别复用，不写 Mix 缓存。使用 `TESTGRAPH_SHADOW_CACHE=0` 可关闭静态缓存并保留测量。工具、环境、版本和工作树必须匹配，当前输入还绑定补丁、清单与源码。缓存命中仍核对源码并重建候选和合同。内容损坏、写锁占用或身份不符时独立重算，不自动清理遗留锁。摘要用于检测污染，不能认证本地写入者。目录提示仅解释影响，无证明不按领域排除。没有 API 变化时跳过静态扫描。

从运行目录的 `result.json` 查看 shadow.cache、shadow.states、times.shadow、times.shadowPublish 和 times.total。冷建发布计入整轮和 costFinalize，单列 shadowPublish，勿重复相加。事前 `shadow.json` 的 analysis.timings 记录实际执行的分项，缺项不按零处理。已冻结的候选不因结果改写。

| 证据     | 复核方法                                                                                                                                                        |
| -------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 采集     | 在 `shadow-review.json` 查看 states.collection。complete 只代表采集核销完成，partial 只包含 stale 已执行身份。无事件、缺批、丢失、歧义和输入漂移需查原因。      |
| 本轮预测 | states.prediction 的 matched-observed 只适用于当前已覆盖身份。检查 observedScope、unknown、漏选、失败及跳过和排除。已观测的直接调用不能证明异步或其他版本覆盖。 |
| 长期策略 | states.policy 保持 blocked。合同完整性、独立盲样、真实数据库与 SQL 性能、撤销补跑和跨版本可比成本仍需独立验收。                                                 |

优先复核自然产生的同输入冷热收据和连续补丁。出现漏选、身份漂移、归属错误或合同缺失时保留安全范围。热态低于一秒只是隔离样本的预测目标。实际回本需等价的原生与候选配对，计入建档、维护、发布、回退及后续完整验证。
