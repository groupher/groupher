# GraphQL N+1 跨规模回归检测

列表及批量读取在单个规模下的 SQL 总数无法反映随返回对象数量增加的查询成本。即使总数持平，也可能出现旧批量查询减少、新逐对象查询增加的情况。本检测使用现有 Scenario SQL 的完整 GraphQL 请求及 Ecto Telemetry，按同一候选版本的 1/20 两个窗口比较 SQL 总量、SELECT 数量和每个指纹的执行次数、绑定组合数。

## 样本合同

P0 用例位于 [GraphQL SQL 用例](../../../../backend/api/test/performance/graphql/n_plus_one_test.exs)，由 [操作文档导出器](../../../../scripts/scenarios/graphql.mjs) 从正式生成文档导出完整 selection 和 fragment。每个 case 在隔离测试库内使用同一批 20 个目标，预热一次后分别采集 1、20 条结果。测试断言实际记录数、身份唯一性、首条结果一致、关键业务字段及非空关联。分页使用 offset 第 1 页，固定配置版本 0。pinnedEntries 必须为空，评论的回复不计入根条目数量。批量状态使用同一已登录用户及有状态和无状态交错的目标。

新增场景步骤：

1. 从前端真实 operation、fragment 和消费场景找到对应已有 Registry ID。
2. 准备具代表性的多作者、关联资源、已授权目标和真实业务数据。在测量窗口之外完成 fixture、异步投影及预热。
3. 在原生 ExUnit case 中调用 SqlCase.request，断言响应及实际规模，使用 SqlCase.publish 输出。
4. 在 [样本矩阵](../../../../scenarios/sql-samples.json) 中登记两个尺寸、identity、fixture 版本及 scalePath。P0 采用 fixture 标识 n-plus-one-v1；规模路径只允许此次 case 声明的变量。非规模参数按实际值生成同组随机密钥的 HMAC 证明，报告仅保留证明，不能用于跨版本参数值对照。两侧必须各自提供有效的 operation、文档、字段路径及用例定义，再核对相等性及其他维度。
5. 登记 Registry 和实际 selection、fragment、后端读取入口的触发路径。复用 [SQL 预算](../../../../scenarios/budgets/sql.json) 的 scaling report 规则，先实测再确定观察线。

## 执行和阅读

在所属 checkout 使用其已登记的隔离 test 数据库。以下命令只运行 P0 归属场景及同一业务 ID 的既有用例。本机显式限定变更路径便于使用局部计划汇总。

```bash
pnpm scenario:run post.page doc.page comment.page article.interaction-states comment.viewer-states --check sql --file backend/api/test/performance/graphql/n_plus_one_test.exs --output .playwright/scenarios/runs/n-plus-one-baseline
pnpm scenario:summary --plan .playwright/scenarios/runs/n-plus-one-baseline/plan.json --artifacts .playwright/scenarios/runs/n-plus-one-baseline --output .playwright/scenarios/runs/n-plus-one-baseline/summary.json
```

受控注入使用独立产物目录：

```bash
SCENARIO_INJECT_COMMENT_N_PLUS_ONE=1 pnpm scenario:run comment.page --check sql --file backend/api/test/performance/graphql/n_plus_one_test.exs --output .playwright/scenarios/runs/n-plus-one-injected
pnpm scenario:summary --plan .playwright/scenarios/runs/n-plus-one-injected/plan.json --artifacts .playwright/scenarios/runs/n-plus-one-injected --output .playwright/scenarios/runs/n-plus-one-injected/summary.json
```

SQL 指纹继续使用原采集器的 SHA-256 形状标识，归一化空白、数字、单引号字面量及 PostgreSQL 占位符，保留不同 IN/VALUES 长度及 JOIN、CTE、子查询的结构差异。ANY 数组内元素不会改变 SQL 形状。单值和批量预加载可能产生不同指纹，因此 0→1 的查询形状切换本身归为 bounded。按 source、verb、fingerprint 聚合 count、distinctBindings 和 queryUs。绑定参数由 Telemetry 提供，只有窗口内的 ETS 保存摘要，结束前仅输出组合数量，缺失标记为 null。参数原值及摘要均不写入产物。仍按请求进程、关联子进程、独立窗口和 unattributed 判断采集状态。

- bounded：单次执行、次数下降或单次形状切换。
- repeated：同一指纹在两侧均有固定的重复执行次数，可继续核对固定开销。
- growth-review：有重复增长，或多个指纹共同造成未由声明批处理解释的 SQL 净增长，尚不足以推断逐对象查询。条件触发的 SELECT 1→10 以及读写类型未确认的 WITH 1→20 均应复核；采集器只记录 WITH 前缀，无法据此确认 CTE 是否只读。
- suspected-n-plus-one：SELECT 执行增量达到目标规模增量，绑定多样性不足以提供高置信度判断。
- high-confidence-n-plus-one：SELECT 执行增量与不同绑定组合增量均达到目标规模增量。
- expected-batch：只有场景报告预算中的 expectedBatches 规则明确说明 source、verb、fingerprint、batchSize、fixedExecutions 和 reason，且两次执行数符合该批量拆分公式时使用。P0 没有登记这类豁免。现有私人状态接口上限为 100，1/20 都在同一批内。
- incomparable、collection-failed、missing、execution-failed：本轮无法得出有效性能结论，并保留执行和采集完整性错误。

Markdown 按 source 和 verb 展示有指纹变化或固定重复的组，两侧总量包含该组全部指纹。增减相抵时提示可能的查询形态变化，待核实，仍逐条列出增减及绑定组合。固定重复单独展示。JSON 保留全部组及全部指纹，包含 Markdown 省略的稳定单次查询。即使组净增为零，增长达到检测条件的单指纹仍按自身证据分类。

两个规模点只能识别明显风险，无法证明更大规模或其他权限组合下的增长规律。既有 SQL 指纹保持原格式，因此 IN/VALUES 长度改变、SQL 结构改变会跨指纹呈现，需结合 source、SQL 总量和具体读取路径审查。此次不上传完整 SQL 文本或参数，也不增加生产采集依赖。

## P0 本地实测

基准提交 cc6a73ef7，dude/interaction-async-a0，原始采样候选为当时未提交的 P0 实现，收尾阶段只修改汇总与 CI，复用原始采样。使用该 worktree 的已登记 test 数据库。正式场景执行结果如下，表中的增量为同一候选的规模差值。

| Operation                | 身份      | SQL 1 | SQL 20 | 增量 | 最大指纹增长 | 绑定组合（对应最大增长指纹） | 结论          |
| ------------------------ | --------- | ----: | -----: | ---: | -----------: | ---------------------------- | ------------- |
| PagedPosts               | guest     |     9 |      9 |    0 |            0 | 1→1                          | bounded       |
| PagedComments            | guest     |    44 |     44 |    0 |            3 | 0→2                          | growth-review |
| ArticleInteractionStates | signed-in |    16 |     16 |    0 |            1 | 0→1                          | bounded       |
| CommentViewerStates      | signed-in |    24 |     24 |    0 |            1 | 0→1                          | repeated      |
| PagedDocs                | guest     |     9 |      9 |    0 |            0 | 1→1                          | bounded       |

运行中 SQL 皆为 SELECT。两轮最终夹具样本的数量和最大指纹增量一致。采用 final-baseline 原始报告。完整场景（五个新 case 和四个既有评论 case）执行器总耗时 45.913 秒，ExUnit 20.1 秒。注入采用 delivery-injection，执行器总耗时 28.670 秒，ExUnit 8.7 秒。执行器耗时包含准备及运行开销；测量窗口内请求耗时与相同 case 的 fixture 用时如下，按毫秒四舍五入，单轮结果不作为延迟预算。

| Operation                | fixture ms | 请求 1/20 ms |
| ------------------------ | ---------: | ------------ |
| PagedPosts               |       2298 | 40 / 39      |
| PagedComments            |       2515 | 94 / 146     |
| ArticleInteractionStates |       1469 | 13 / 18      |
| CommentViewerStates      |       1545 | 26 / 38      |
| PagedDocs                |       4064 | 59 / 216     |

PagedComments 的总体 SQL 44→44。组内指纹变化如下。

| 来源                  | 组总量 | 指纹前缀 | 执行次数 | 绑定组合 |
| --------------------- | ------ | -------- | -------- | -------- |
| comment_bodies SELECT | 3→3    | ba692852 | 0→3      | 0→2      |
| comment_bodies SELECT | 3→3    | b85c995f | 3→0      | 2→0      |
| users SELECT          | 5→5    | 143f71dd | 0→2      | 0→1      |
| users SELECT          | 5→5    | 28b96e7d | 4→2      | 2→1      |

users 的其余稳定指纹执行 1→1。上述两组均为可能的查询形态变化，待核实，暂不能根据指纹证明批量预加载或逐对象查询的具体行为。固定重复指纹 communities 4→4（组总量 5→5）、community_dashboards 5→5、community_lifecycles 5→5 均只有一个绑定组合。CommentViewerStates 总量 24→24，其中 community_dashboards 与 community_lifecycles 的固定重复各 2→2、参数组合各 1→1，users 组也有指纹替换且总量 3→3。当前没有高置信度的正式业务 N+1 证据。

受控回归在 PagedComments 的响应探针中执行每根评论一次按作者 login 读取。保持业务返回断言，SQL 45→64、增量 19，users 指纹 8be261135be67f640a9bb6ccf87a5a9d55969841d27c076f383360c58a0b138f 执行 1→20、不同绑定组合 1→20，判为 high-confidence-n-plus-one。汇总 blocking=false，新增 SQL 与 SELECT 规则均报告 new-regression。注入只在明确开启的 ExUnit 路径存在。

## CI 与后续

PR 的 affected 和 Nightly 的完整计划使用已有 scenario-performance 工作流。公共测量器变更选择全部 P0，单一 Post selection 选择 Post P0，无关 CSS 不选择 P0。候选 report.json 保存可复算的聚合及样本凭据，Performance summary 增加 N+1 区域。当前所有新增预算为 report。建议先积累 PagedPosts、PagedDocs 的 CI 样本，再考虑其规模总量严格规则；PagedComments 的指纹增长需先查明。

首次接入时，目标分支旧汇总器负责已批准策略和既有完整性检查。基线 SQL 执行由目标版本 Registry 发现实际存在的 case，以原候选计划派生执行子计划，并由目标版本自己的 Runner 执行。新增 case 在旧版本未登记时，从基线执行子计划省略，原候选计划保持不变。原始子计划和目标 Runner 原始报告另行上传。适配器核验子计划 ID、基线提交、运行身份、样本摘要及登记维度后，将实际采集结果关联回候选计划，保留子计划 ID、未登记 case 和目标 Runner 提交凭据。已有 case 保留其实际基线定义及维度，测量器变化仍显示 measurement-mismatch；未登记或缺失样本显示 reference-missing，真实基线执行失败显示 baseline-failed，不能视为通过。目标版本已有严格规则的核销保持原机制。

已批准汇总器输出 performance-summary.json，来源为 target-branch。首次接入补充步骤在已批准汇总及执行器完整性检查完成后，使用候选汇总器输出独立的 performance-observation.json，来源为 candidate-observation，并在 JSON 标明已批准和候选策略的提交来源。数值风险保持 report-only；候选观察的执行、采集、样本缺失、组内不可比错误仍导致失败。合入后已有批准的汇总器直接生成 N+1 摘要，跳过候选观察步骤。目标版本登记和样本定义一致时，基线 Runner 原样使用原候选计划。Nightly 同样走该流程。

本地模拟通过提取 cc6a73ef7 的原始汇总器与样本清单，将四个已登记的旧评论 case 的七个样本用于模拟基线，五个新增 case 的十个样本保留真实缺失状态。模拟基线度量器摘要按目标版本文件重新计算，七个旧样本均为 measurement-mismatch，新增样本为 reference-missing；旧汇总结果与候选观察各自 non-blocking，后者显示五个 N+1 结果。模拟中的基线样本用于检查计划、产物和信任边界，不代表新一轮真实目标版本采样。脚本合成用例另核对了可比基线、执行失败、候选完整性失败和合入后直接使用原计划的路径。真实远程 CI 尚未触发，留待 PR 验证。

本地原始报告保存在所属 checkout 的 .playwright/scenarios/runs/n-plus-one-p0-20261221/final-baseline 和 delivery-injection。收尾后的可复算汇总分别位于同目录的 r1-r5-review/normal/summary.json、r1-r5-review/injected/summary.json，Markdown 与 JSON 同目录。首次接入模拟及两份独立汇总保存在 r1-r5-review/ci-simulation。原始采样及历史轮次保留。
