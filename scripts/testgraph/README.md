# TestGraph 本地验证

从仓库根目录运行。沿用现有后端测试库和工作树要求，CLI 不依赖 Dev Hub。

- `pnpm verify:affected --backend --testgraph` 默认进入本树连续反馈。加 `--no-continuous` 单次使用原有 TestGraph 范围，保留 Mix stale 和全量回退。
- `pnpm verify:affected --backend --full --testgraph` 执行完整后端验证。上次同环境的失败、改动测试和具有同路径的源文件对应测试优先。其余文件独立执行，前一批失败也继续。各批不重叠。
- 去掉 `--testgraph` 和周期参数恢复原生验证。CI 沿用原生入口。

[入口](../verify-affected.mjs) 调用[本地执行器](daily.mjs)。首次全量通过 Mix dry-run 和 [ExUnit 事件](formatter.exs) 发现身份，保留排除和跳过项。[发现缓存](archive.mjs) 校验工具版本、环境、命令、输入和清单。独立测试文件变化时重新发现对应文件，共享输入变化、删除、版本变化或缓存损坏时重建。没有完整依赖图时保留 `proof-graph`，由 [V3 Planner](../verification/testgraph.mjs) 冻结全量范围。缓存和历史只影响顺序。规划异常时执行原生全量，运行中发生漂移或身份不一致时不能签收。

每轮在 `.playwright/testgraph/<运行 ID>/` 保留原生事件和 `result.json`，成功规划的全量另有 `plan.json`。时间单位为毫秒，维护耗时包含发现。首次完整核销且成功才发布发现缓存，失败记录单独保存。当前文件级顺序不提供完整动态调用链或跨环境索引。全量计划同时登记到本树 V3 验证记录。使用输出的 `bind.verificationId` 和 `bind.attempt` 查询，勿与本地运行目录名混用。

回归入口为 `node --test scripts/testgraph/*.test.mjs scripts/verification/testgraph.test.mjs scripts/verify-affected*.test.mjs`。参见[调度与失效测试](daily.test.mjs)。

## 本地连续反馈

V1 仅在本地后端单独选择 TestGraph 时默认启用。前端、混合验证和 CI 不变。

```sh
# 每次修改后
pnpm verify:affected --backend --testgraph
# 查询进度，不启动测试
node scripts/testgraph/continuous.mjs
# 最终交付
pnpm verify:affected --backend --testgraph --finalize
node scripts/testgraph/continuous.mjs
```

默认周期名为 `default`。交付需退出 0 且 `acceptedCurrent: true`。完成后再执行会保存前一次记录并按当前基线开始新周期。并行任务在日常和最终命令中都加 `--continuous feature-one`，查询时也传入名称；显式命名的已完成周期不能追加。单次退出用 `--no-continuous`，独立全量用 `--full`，两者可能刷新全局 `failures.json`，但不改动连续会话的待回放清单，也不能替代 `--finalize`。若周期损坏或锁冲突，先核查持有者和已有收据，不能覆盖其他会话。需原生验证时使用 `pnpm verify:affected --backend --full`，单独记录结果，不能据此伪造周期签收。

这是本地优先反馈路径，不能用于 CI，也不授予 L3/L4。会话固定第一次的基线和原生命令参数；没有编辑次数限制。反馈按本周期待回放失败文件、直接修改的测试、源码同路径测试及已核对的历史 Resolver 调用安排，最多两批 Mix，本周期失败先执行。新周期不从独立验证的 `failures.json` 导入待回放清单。没有可用反馈文件时保守执行完整验证。显式 `--full` 始终执行全量。反馈全部通过也只返回步骤结果，会话仍为 `pending`，不能当成完成交付。范围提示没有覆盖证明；共享输入、跨模块合同和原有 `requiresFull` 义务都由最终完整核对兑现。

当整份累计改动中的 API 输入只涉及登记的 Resolver 源文件和普通测试时，首次反馈也可只读复用本树 `.playwright/testgraph/discovery.json` 的历史直接调用。它与完整验证使用同一版本绑定，核对工作树路径、Elixir/OTP、命令参数、环境、采集器、格式器、锁和配置，以及完整测试文件清单、文件摘要和原生身份。档案另外保存剔除三目标源码后的共享输入摘要和三个目标各自的摘要；未声明改动的目标必须仍匹配。即使 HEAD 已变且当前补丁只改 Resolver，旧共享输入也不能混用。当前缓存版本升级后，缺少这些字段的旧档案一律拒绝。

有效热档案只会随原本需要的完整验证产生：三个目标都存在、发现需要重建或刷新、没有待优先反馈的历史失败、原生完整成功、追踪归属/计数/身份及输入核销全部完成后，沿原有发布流程保存。有可信候选的局部反馈批次不建档、不追加采集。没有候选时回退到完整验证，满足发布条件时可建档或刷新档案。`resolver.scope: resolver-module` 表示命中过去直接调用该 Resolver 模块的测试，**不能声称精确命中这次修改的方法**。状态中的 `resolver.reason`、`hits`、`archiveDigest` 和 `version` 保留本轮依据。冷档案、版本或环境变化、未登记共享 API 改动、测试增删/修改、身份不符、缺调用及输入漂移都不产生关系候选；已有失败和直接改测仍可反馈，无可靠候选则扩大到全量。最终累计全量义务保持不变。

状态保存在本树 `.playwright/testgraph/continuous/<会话>.json`，逐步记录输入、失败、执行方式、退出码、收据和耗时；反馈原始事件位于同目录的独占批次文件夹。已完成批次的失败在后批中断时仍保留，下次优先回放。`--finalize` 重新核对固定基线以来的累计输入并运行现有全量路径，只有原生通过、完整身份核销且输入未漂移才能将状态设为 `complete`。前批失败记录不会被覆盖。三域影子审计单独记录在 `monitorAudit`，仅用于观测。审计不完整时不能据此缩减范围或宣称三域已核销，原生全量结论仍由执行、身份、输入及收据共同决定。中断、缺失事件、规划回退缺乏完整核销或漂移均不能结束会话；保留证据后修复并重新执行 `--finalize`。原有真实数据库、SQL 性能和正式 CI 验收仍需完成。

只读输出中 `freshness` 为 `current`、`stale` 或 `unknown`；`receiptCurrent` 同时核对本树 UUID 运行目录、收据 ID、发布的验证 ID 和尝试号及收据摘要。只有 `acceptedCurrent: true` 才表示已完成会话仍匹配当前输入和收据。历史 `complete` 不代表后续修改也通过；显式命名周期完成后，新改动应使用新会话名。会话名长度为 1 至 80 个字符，首字符必须是英文字母或数字，其余只允许英文字母、数字、`_` 和 `-`，不接受路径。

同一会话通过独占 `.json.lock` 防止并发。正常错误会释放自己持有的锁；进程被强制终止可能留下锁和 `running` 状态。锁保存 PID、UTC 启动时间和本轮随机标识。人工恢复前用 `LC_ALL=C TZ=UTC ps -o lstart= -p <PID>` 与锁内启动时间比较。相同表示原进程可能仍在运行，不得删除。PID 已复用或原进程退出时，仍需确认原测试子进程已结束且锁内容未改变，方可由操作者移除对应锁并保留原始事件。缺失启动身份、进程查询异常或无法核实时保留锁。工具不会自动删除遗留锁。下一步会登记被中断的 attempt，旧步骤不能签收。

五步对照以每步原生验证的 A 为基线，B 前四步反馈、第五步 `--finalize`；两边使用同输入及等价缓存。报告故障发现延迟、每步等待、维护/回退、完整实验墙钟和最终验证成本。没有完整配对时不报告实测净收益。定向回归：`node --test scripts/testgraph/continuous.test.mjs scripts/testgraph/resolver-feedback.test.mjs scripts/verify-affected.test.mjs`。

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

## CI 独立业务选测对照

[业务范围规划器](backend-scope.mjs) 接受真实业务 `base/head`、待执行提交、源码路径和明确 MFA。分别扫描历史基线与执行树，将两侧消费者及历史业务补丁修改的测试并集交给现有 [执行与核销器](backend-probe.mjs)。源码必须在业务范围内变化，且执行树与历史业务 head 的对应 blob 一致，否则拒绝实验。历史补丁不是当前 PR 全部范围；产物分别记录历史 `business`、累计 PR 的 `mergeBase/prChanged` 与实际合成 `head`。

`consumers.exs` 可直接接收 `GroupherServer.Auth.CredentialManagement.page_size/1` 等明确 MFA。函数根保留同模块的间接调用，不再先以全部公开函数的最短路径覆盖。新增函数在旧树缺失时标为 `signature-absent`；执行树缺失签名则拒绝规划。`targetsWithoutConsumerPaths` 标出尚无静态消费者路径的目标，不能把变更测试并集称作图命中。模块名形式仍用于原有只读调查。 声明式默认参数头只在完整元数已有实现时建立低元数包装根，并补包装函数到实现与默认值依赖的边；无实现声明和没有默认值的其他重载不会被当成实际根。默认值依赖只用于保守扩大调查，不提供排除证明。

仅 PR #789 最新 head 的提交标题含 `[testgraph-credentials-v1]` 才开启 Credentials 实验，先验证合成提交第二父。八片原生全量保持不变，上传逐用例收据。第 7 片在原生、Search 与计时上传后，获取完整 PR 和样本历史并确认 merge-base，使用独立数据库执行选中测试；正常执行不做故障注入。汇总核对同次运行、尝试、合成提交、八片完整清单以及选中身份和状态。后续普通提交自动关闭；同 head 的 Actions rerun 可复现。Credentials 优先于原有 EventHub 标签，两种实验互斥。

当前 Credentials 样本来自 #785：`e7bb79d4b^ → e7bb79d4b` 中的 `page_size/1` 与 `PagiCost.for_offset/1`。后者的 Schema complexity 回调尚无完整静态边，动态分派、宏、跨进程及 `Persist/Publication.inserted` 也未证明。本实验始终 `requiresFull=true`，不能替代正式门禁。无真实失败样本时 `missedFailures=null`，不能据此宣称没有漏选。等待、冷启动、建库、规划、执行、核销应分别计时，累计执行差异不能当作 PR 墙钟收益。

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

## CI 冻结证据复核

[只读入口](ci-evidence.mjs)把原生执行结果、登记范围与静态依赖提示分列，不接入工作流、不执行浏览器或 Mix、不改变正式全量门禁。从仓库根目录运行，需现有 Node 与 Playwright 依赖。`--head`、`--base` 必须是已存在的真实提交；浏览器输入使用该提交原生全量运行产出的 `scenario-plan.json` 和 `full-e2e/e2e/report.json`。

```bash
node scripts/testgraph/ci-evidence.mjs \
  --base "$BASE_SHA" --head "$CANDIDATE_SHA" \
  --plan "$PLAN_JSON" --report "$BROWSER_REPORT_JSON" \
  --browser-discovery "$NATIVE_DISCOVERY_JSON" \
  --out /tmp/testgraph-ci-evidence.json
```

入口逐一校验计划 ID、registry 与 selector 摘要、report 的 sample 摘要、候选版本、来源路径和无重试成功状态。完整键集合来自独立原生 discovery，并与指定提交的 registry、实际 report 双向核对；diff-scoped `plan.selected` 只绑定计划身份，不能作为 `--full-e2e` 的全量集合。`--browser-discovery` 必填，格式为 `{commit, tests: [{key, source}], artifact}`，artifact 是 tests 的标准 digest，source 是原生发现位置；必须保留原始发现来源，不得从 plan 或执行 report 反向生成。缺少清单、摘要、重复身份或双向差集均拒收。`rawInputDigests` 保留原始输入文件 SHA256。依赖映射读取指定提交的 Git blob，不读取正在协作修改的前端文件，包括：

- 业务 registry 归属和显式 triggers。
- 场景源文件到字面量 import 的静态闭包，未解析 import 单列。
- 既有场景 selector 选出的范围，与原生实际完整集合核对。

浏览器完整通过记录是动态执行凭证，不能证明运行时依赖完整。静态 import 只提供正向依赖提示，缺少映射、非字面量依赖、未知改动和无法证明的因果独立性仍保留全量。`dependencyHintsOnly` 和 `omittedObservedCumulativeMs` 只是基于已观察用例时长的影子估计；累计用例时间不能当作双 worker 墙钟收益，`measuredSavingsMs` 为 0，`wallClockSavingsMs` 为 `null`。

可用 `--comparisons /tmp/comparisons.json` 追加真实历史差异，每项为 `{"name":"说明","base":"真实提交","head":"真实提交"}`。历史差异在指定候选的完整观测集合上重放，不是历史运行结果。旧路径、清单不完整和未知输入都保留回退原因。只按修改的 spec 选测会漏掉 fixture 的正向依赖，见[反例测试](browser-evidence.test.mjs)。

后端可选参数为 `--api "$FROZEN_API" --discovery "$DISCOVERY_JSONL" --runtime "$RUNTIME_JSONL" --runtime-exit 0`。`api` 是已获授权的隔离环境中原生执行使用的冻结 API 目录；使用[原生格式器](formatter.exs)分别采集 `mix test --no-compile --dry-run` 和实际测试事件，保留实际参数、退出码与原始日志。`TESTGRAPH_API` 使用 `pwd -P` 的规范路径，`TESTGRAPH_EVENTS` 每批使用新的文件。准备数据库仍走原生 Mix 入口，不能拿 dry-run 的 `passed` 状态宣称测试已经执行。

后端输入按指定提交逐文件验 hash，再核对独立文件扫描、原生发现身份、实际事件子集与退出码。输出区分发现时的 passed/excluded/skipped 和实际执行状态；局部实际执行不能冒充全量覆盖。首次新建影子分析要求当前 checkout 与指定提交、所有扫描文件完全匹配，不允许以漂移后的工作树充当历史版本。

如果已有该版本的完整后端影子证据，可用 `--shadow "$PRIOR_EVIDENCE_JSON"` 重放。该模式仍核对冻结 API 的所有文件、候选/基线 SHA、完整清单、源摘要和分析器摘要；当前 checkout SHA 单列，不与历史候选混用。这样后续协作改动不必覆盖回历史版本，也不需要重复启动 BE 验证。缺少或不一致的冻结凭证会拒绝签收。

针对性验证：`node --test scripts/testgraph/browser-evidence.test.mjs`。这组测试覆盖独立 registry 缺项、重复/缺失/失败/重试、摘要漂移、动态未知输入和 spec-only 漏掉 fixture 依赖等反例。
