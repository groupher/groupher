# Monitor V3 第五轮复审验收

状态：1个P1与1个P2已完成修复、专项与完整回归；证据归档后分批本地提交，不push。

基线85080f400，分支dude/monitor-v3，沿用 `/Users/xieyiming/.codex/worktrees/monitor-v3/groupher`。本轮限1个P1与1个P2，不启动共享应用环境，不push。

## 根因与实现

P1：新社区只有W2可见，首次Producer超时/unverified或Collector拓扑不可验证时，原初始化仍按W2执行并发布unavailable。scheduler_until、attempt_until和completed_until都可能将晚窗固化为下界。修复为无历史State且首次证明不可信时直接返回source_unavailable，不执行检测发布；当前健康由SourceHealth/Summary表达。恢复后正常Cron重新初始化，检出Global/Community原W1的6个冻结成员。原CAS、Attempt发布条件、UTC半开窗、留存与每范围每Detector最多4窗不变；不回拨进度，不增加重试或迁移。

P2：第四轮Phoenix模板合并覆盖全部原字段，无法支持“直接消费共享报告”的强结论。现在独立8例逐份消费state+offset对应报告，只对三个时间字段应用同一毫秒偏移，保留协议、producer_id、状态及所有计数；经Req.Test健康HTTP、真实ProducerHealth.validate、SourceHealth和Mcp.Health.coverage验证窗口资格。其他动态场景使用独立构造器，不再读取伪共享模板。Worker真实生成报告的17项既有协议回归同时复验。

## 回归与边界

新增三条连续恢复回归：W2先入库，首次HTTP timeout、Producer unverified、Collector暂不可验证；随后W1六条入库、健康恢复，再用真实Job自然追平。核对Global与Community原始窗口、6个call_id和Evidence、跨社区拒绝、重复执行与四窗上限。首次不可信时不留下可能错误的DetectorState进度。未用Findings.scan替代Job、未手工回拨游标。

最初21例基线18通过/3业务失败，原始日志r5-baseline-red.log。首轮修复与合同分离29/29，r5-focused-green.log；中间动态helper括号错误属于编辑错误，不计业务红。最终红测进一步将首次进度断言放到恢复与W1检出之后，实际确认恢复后进度仍越过W1：3600秒超过四窗允许的2700秒。修复版本继续完成后续原W1 Finding及Evidence读回断言。

外部边界：HTTP使用Req.Test，Collector启动时刻由夹具设置，Call通过真实Repo落库；Job、Lifecycle、Evidence与范围校验使用真实实现。共享报告仅平移时间以满足读取新鲜度，不注入通过coverage。Worker POST使用受控fetch结果，未部署，也未声称生产规模容量已验证。

## 验证与证据

工具链沿用 `.playwright/monitor-v3/toolchain/activate.sh`。后端从backend/api运行，`ERL_FLAGS='+S 4:4' MIX_ENV=test mix run --no-start ../../.playwright/monitor-v3/test-with-pool.exs <files> --max-cases 2`，pool5。原始红绿、SQL及完整回归日志保留本worktree忽略目录`.playwright/monitor-v3/`，最终结果见文末。

无schema变更。代码回退不会自动撤销已发布Finding/Attempt事实；本次首次未知没有发布事实，已有进度仍走原保护。100/1000社区基准、架构重构、dev/Bun集成、新功能与部署仍排除。

当前联合结果：Monitor与HTTP范围专项201/201（含既有performance），72.4秒；Worker协议4文件17/17，1.70秒，类型检查通过。最终style、context、严格编译与docs:check全部通过；[结构化结果](review-r5-validation.json)绑定待验2文件SHA256与原始日志SHA。没有调整skip/exclude、阈值或超时预算。

[基线原始红测](review-r5-baseline-red.txt)保留26通过/3失败的完整输出，仅去除终端控制字符和末尾空行；未删失败历史。源码全补丁与未经处理日志保留于私有r5-candidate.patch及r5-*.log。

[实际SQL](review-r5-sql.json)由真实Job采样，包含Global及一个Community、各两个Detector，排除夹具准备。首次不可验证只有10个SELECT事件，没有INSERT/UPDATE；健康恢复重新初始化后有界补算4窗。重复的原有900/3600秒可信pending场景也保留。此处仅为单社区受控采样，不是生产P95或规模容量结论。

完整后端使用公开Dev Hub drop/create/migrate建立空的本checkout test库，pool5/max_cases4/ERL +S4:4；结果见文末。共享应用环境不启动，初始状态、配置及其他运行另行核对。

首轮空库完整回归：3638通过、1失败、45 skipped、56 excluded，共3740例；ExUnit1116.6秒、进程1123.664秒。唯一失败是CMS Assets的101 draft refs替换规划用例，60秒超时于collect_usage_batches数据库读取路径；非Monitor断言。[失败原文](review-r5-full-first.txt)与完整私有日志均保留。

按仓库规则经公开入口重建test库，相同seed660780、原60秒限制、max_cases1聚焦复跑该用例，8.9秒通过（1 passed，52按位置排除）。没有修改Assets代码。单项新库通过尚不能排除全库顺序或竞争，因此在源码、pool5/max_cases4与超时预算不变的条件下，再用相同seed执行空库全量。[隔离记录](review-r5-triage.json)明确保留首轮失败，不将其冒称通过；尚未声称找到确切根因。

## 最终交付

同seed660780、重新建立的空库全量：**3639 passed、0 failures、45 skipped、56 excluded**，共3740例；ExUnit632.4秒、进程639.204秒。源码2文件全程SHA256一致，pool5/max_cases4/ERL +S4:4及超时、skip/exclude与首轮相同。见[原始结束输出](review-r5-full-final.txt)、[验证汇总](review-r5-validation.json)。首轮Assets超时在新库单项及同seed全库均未再次出现，确切原因未定位，未改Assets代码或放宽预算；首轮失败日志完整保留。

[环境核对](review-r5-runtime.json)：owned运行始终停止、23个端口无监听，registry字节、其他运行及env文件字节均同初始；仅重建本checkout的test库，没有启动或变更共享应用环境。测试库及私有日志保留供复验。

代码与回归作为第一笔提交，当前指南、历史验收表述更正和本轮证据作为第二笔提交。每批核对明确路径、cached name-only/stat/check及完整补丁，执行标准hooks；最终SHA、空Git状态及2个已提交源文件的SHA对应关系写入私有r5-final-git-status.json并在交付回复报告。不push、不开PR、不合并、不部署。

## 复验命令

仓库根目录先执行工具链激活；公开数据库命令只操作登记test库：

```bash
source .playwright/monitor-v3/toolchain/activate.sh
pnpm devhub db drop --target test
pnpm devhub db create --target test
DB_POOL_SIZE=2 ERL_FLAGS='+S 4:4' pnpm devhub db migrate --target test
pnpm --filter @groupher/mcp-server exec vitest --config ./vitest.config.mts run src/producer-delivery.test.ts src/producer-health.test.ts src/producer-health-http.test.ts src/worker-disabled-health.test.ts
pnpm --filter @groupher/mcp-server run type-check
pnpm docs:check
```

以下从backend/api运行，前缀统一为`ERL_FLAGS='+S 4:4' MIX_ENV=test`：

```bash
mix run --no-start ../../.playwright/monitor-v3/test-with-pool.exs test/groupher_server/monitor/mcp_frontier_round4_test.exs --max-cases 2
mix run --no-start ../../.playwright/monitor-v3/test-with-pool.exs test/groupher_server/monitor test/groupher_server_web/mcp_monitor_test.exs test/groupher_server_web/monitor_review_scope_test.exs --include performance --max-cases 2
mix run --no-start ../../.playwright/monitor-v3/test-with-pool.exs test/groupher_server/cms/assets_test.exs:778 --max-cases 1 --seed 660780
mix run --no-start ../../.playwright/monitor-v3/test-with-pool.exs --max-cases 4 --seed 660780
mix lint.style
mix lint.context
mix compile --warnings-as-errors
```

首轮全量未显式指定seed，ExUnit实际生成660780；最终重跑显式固定同值。公开drop/create/migrate在两次全量及中间单项隔离前各执行一次，日志分别为r5-db-*、r5-triage-db-_与r5-retry-db-_。实际数据库归属由Dev Hub与后端Guard核验，不能将上述命令用于其他checkout的库。

代码提交：`aca735b6612cf926fb7e539548f61093a9bc29fb`，标准hooks通过，两个源文件与最终验收版本逐一SHA256一致。当前指南及证据由本次第2笔本地提交归档。
