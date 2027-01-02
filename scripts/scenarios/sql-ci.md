# SQL CI 阶段计时与影子对照

`scenario-performance.yml` 的 SQL job 对选中的 SQL 计划始终执行正式 candidate。基线包含场景执行器和 SQL case 支持文件时尝试执行 baseline，缺失则跳过。基线准备或测量失败会记录失败状态，交由目标分支汇总策略处理。`sql-ci.mjs` 仅记录阶段时间、分析缓存摘要与增量预测，不修改正式计划或样本。

`phase <收据> <阶段> <cwd> <命令> ...` 记录开始、结束、耗时和退出码，并返回命令退出码。收据包括 PostgreSQL 镜像加载或构建、启动与就绪等待，以及每侧安装、Mix 依赖、数据库准备和采样。PR 只读同一 PR 验证过的镜像归档，身份不符或恢复失败时完整构建。归档下载另计入 GitHub 原生步骤。SQL 与 bundle 独立启动，按相同提交、分类器和选择入口生成计划。SQL 保存正式计划，汇总核对两端计划摘要、分类、选中状态与实际执行结果。候选 pnpm 安装用于计划生成和后续业务测量，两侧依赖安装串行，应用编译与 PostgreSQL 启动并行，各自记录 compile 阶段。精确应用缓存按 checkout、环境、工具链与输入隔离，恢复后仍执行 Mix 编译。两侧按原顺序分别从空库迁移并测量，避免集群角色竞争。并发阶段的耗时按实际时间区间计算，不能相加作为墙钟。采样执行器包含文档导出与 ExUnit，不等同于单个请求耗时。checkout、工具链和缓存等待由 GitHub 原生 step 时间补充；job 排队由工作流时间线补充。

计时收据、缓存与影子结果统一放在已忽略的 `.playwright/scenarios/sql-ci/`，不能写在仓库根目录，否则正式固定提交检查会正确拒绝未跟踪产物。阶段入口自动创建收据父目录。SQL artifact 明确上传该隐藏目录中的计时与影子观测文件并开启 `include-hidden-files`，保留正式 `baseline-sql/sql/report.json`、`candidate-sql/sql/report.json` 的 artifact 相对路径。确定性指纹纳入事务数和作者查询增长，排除查询、排队和解码耗时。缓存采用 `sql-shadow-v3`，不读取旧版摘要。

`key <计划> baseline|candidate` 固定真实提交 SHA、选定 case 的 source/维度、数据库 profile 与工具链。PR 只读影子缓存；仅 dev/main 的 push 发布当前 candidate SHA 的成功实测摘要，供以后以该 SHA 为 baseline 的运行观察。两侧 key 分开计算，均只接受十六进制摘要。缓存不存文档、变量、SQL 或原始样本，仅存测量上下文与逐样本确定性摘要。缓存永远不作为可信门禁输入；缓存故障不改变正式验证结果。

`shadow <计划> <baseline报告> <candidate报告> <缓存> <阶段收据> <输出>` 核对报告版本、SHA、side、计划、成功状态、样本摘要及每个预期维度的唯一采集。缓存还需匹配 baseline SHA、原始 candidate side、工具链、测量器、锁文件和 profile，并与本轮 fresh baseline 逐项对照。耗时仍须本轮实测；一次匹配只能证明本轮确定性摘要相同，不能证明长期稳定、跨 runner 耗时可比或正式替换等价。

增量预测只对“全部变更均为已登记的原生 SQL 测试文件”按 source 缩小范围。任何未知路径保守全选。实际执行仍覆盖正式计划全部 case，逐样本检查预测省略项。混淆矩阵的标签是**确定性输出是否变化**，包含次数、行数及无耗时的重复指纹；未变输出不证明业务路径未受影响。测量器、工具链、case 定义、变量或夹具不匹配的样本单列不可比；缺报告时矩阵为 `null`，不能解释为零误报。没有独立历史缓存时不报告真实命中。

目前实际省时恒为零，潜在省时为 `null`：正式耗时测量仍完整执行，不能把 baseline 整步耗时当成确定性缓存收益。下一步依据阶段收据选择准备阶段优化；未经等价证明，不切换门禁。

轻量验证：`bun test scripts/scenarios/sql-ci.test.mjs scripts/scenarios/baseline-sql.test.mjs`。真实 SQL 验收继续使用现有 workflow，不因影子结果追加运行。
