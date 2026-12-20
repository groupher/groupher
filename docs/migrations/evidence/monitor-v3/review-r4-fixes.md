# Monitor V3 第四轮复审验收

状态：两项P1已先复现再修复，联合验收、空库完整回归及环境核对全部通过；仅本地提交，不push。

基线`10e0442a6f7f6be0866d7088b828ff203b001732`，分支`dude/monitor-v3`，worktree `/Users/xieyiming/.codex/worktrees/monitor-v3/groupher`。本轮仅修两项P1及直接相关测试、当前指南与证据；共享运行环境不启动、不切换，不push、不创建PR、不合并、不部署。

## 根因与修复

| 项目                   | 基线业务错误                                                                                                                                                               | 修复                                                                                                                                                          |
| ---------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| P1-01 新社区乱序漏检   | 无State时最早可见W2 Call被用作初始窗口。Producer前沿还在W1，首次尝试仍发布W2 unavailable及游标；W1随后入库也被真实Cron永久跳过。                                           | 初始UTC半开窗取可见Call与可信投递前沿中较早值，并受30天留存边界约束。不是固定回退一窗。第一份报告复用于首窗，保留4窗上限与原CAS/Attempt保护。                 |
| P1-02 当前在途阻塞历史 | ProducerHealth.qualify原本允许前沿已覆盖的旧窗，SourceHealth却因当前pending/failed先把Collector local.state改成unavailable。共享Coverage追加not_observed，完整旧窗被拒绝。 | 保留Collector自身事实与Producer状态，由既有qualify按指定窗口判断。Summary显式保留当前pending/failed unavailable提示，旧窗runtime可用，当前状态不冒充healthy。 |

实现不增加投递重试、旧格式适配、全局healthy转换或新数据库迁移；不放宽阈值、拓扑、留存、采集失败、未核验前沿、Attempt期限及发布原子保护。已知历史不可补证窗口仍按第三轮语义保持unavailable并有界追平。

## 先红后绿与两端合同

首次在未改生产代码的基线上运行11例：2通过、9失败，均为实际业务断言（缺少W1 Finding、应有4条Global/Community发现实际0、窗口覆盖false及游标停滞）。补齐联合保护和共享Worker夹具后，最终18例在同一原基线重跑：7通过、11失败；测试准备、编译或环境失败不计业务复现。第二次红测完成后恢复候选生产代码，未丢弃失败历史。

- Phoenix聚焦：`mcp_frontier_round4_test.exs`18例。真实`Jobs.McpFindings.perform_at`经SourceHealth、ProducerHealth.validate、Mcp.Health.coverage、API.Coverage、Repo及Lifecycle发布；未注入通过的coverage，未手动回拨游标，也未用Findings.scan代替Job。
- P1-01：W1六条参数错误仍在途，W2正常Call先入库；900/3600秒两档乱序。确认后正常Cron检出Global及目标Community的原W1，精确核对窗口、6个冻结call_id与Evidence，其他社区读取被拒，重复调度不重复计数、不倒退，单次最多4窗。
- P1-02：pending/failed分别覆盖前沿距窗末端-901/-1/0/+4秒，独立核验当前和前一基线窗。与固定[09:45,10:00)等价平移的窗口仍经真实时间新鲜度校验。连续三轮Cron有新pending且前沿推进，完整旧窗可推进；未确认下一窗不能恢复既有问题。
- 保护反例：基线采集失败只阻止授权率，当前参数窗仍可用；当前采集失败、未知归属、健康历史截断、Producer拓扑未核验及unverified均不得被完整前沿放宽。来源摘要保留当前pending原因，旧窗成功率及coverage仍可读。
- Worker的`producer-delivery.test.ts`通过真实`createMcpInsightsDelivery`的begin、POST结果和health生成同一份`backend/mcp/test/fixtures/producer-window-frontiers.json`。Phoenix读取同一夹具、平移时间后由真实验证器及SourceHealth驱动Job。Worker另测早窗6条在途、晚窗成功先确认的实际协议。每次写入只一次，不新增重试。

外部边界：Producer健康HTTP使用Req.Test替代远程Worker及认证网络；服务token仅限测试缓存。Collector使用真实进程并将启动时刻设在被测窗前；Call持久化、Job、事务、Lifecycle、Evidence及权限范围是真实实现。Worker POST由受控fetch返回成功/失败；没有部署或声称生产拓扑已验证。

## 命令与原始证据

工具链：`source .playwright/monitor-v3/toolchain/activate.sh`。后端从`backend/api`运行，固定`ERL_FLAGS='+S 4:4' MIX_ENV=test`及私有`test-with-pool.exs`（pool5）。所有日志保留在本worktree的忽略目录`.playwright/monitor-v3/`。

```bash
mix run --no-start ../../.playwright/monitor-v3/test-with-pool.exs test/groupher_server/monitor/mcp_frontier_round4_test.exs --max-cases 2
pnpm --filter @groupher/mcp-server exec vitest --config ./vitest.config.mts run src/producer-delivery.test.ts src/producer-health.test.ts src/producer-health-http.test.ts src/worker-disabled-health.test.ts
pnpm --filter @groupher/mcp-server run type-check
```

原始红测：`r4-frontier-baseline-red.log`（11例）、`r4-final-tests-baseline-red.log`（最终18例）。首轮候选23/23：`r4-first-green.log`；联合聚焦18/18：`r4-frontier-focused.log`；Worker最终4文件17/17、类型检查通过：`r4-worker-final.log`、`r4-worker-typecheck.log`。最初Worker fixture生成器在根目录引用tsx失败以及fixture缺失属于准备错误，修正为Node26原生TS后重跑，不计复现或通过。

## 综合回归与SQL

Monitor联合套件（全Monitor目录与MCP HTTP专项）189/189、76.9秒，显式包含既有performance；最终测试alias/SQL采样整理后，18条新回归加HTTP范围隔离专项19/19、3.2秒。应用源文件未再变化，最终6文件SHA256清单由[验证汇总](review-r4-validation.json)绑定；189项的早期测试版本差异仅为后续alias与采样字段整理，业务断言未变。

`mix lint.style`、`mix lint.context`、`mix compile --warnings-as-errors`、`pnpm docs:check`及Worker类型检查均通过。首次style仅指出新增测试alias顺序，整理后Raw SQL、模块布局及wrapped inline do均通过；不把它当业务红测。Monitor联合命令误列的两条不存在HTTP路径不贡献用例，未声称覆盖它们；实际HTTP范围隔离由最终19项及完整套件验证。

真实Job采样包含Global和一个Community、各两个Detector，排除夹具准备；[SQL原始语句与耗时](review-r4-sql.json)记录事务、表、语句及次数。初次乱序pending：70个SQL事件/11.373及10.603ms；确认后900秒乱序补算2窗：136个事件/22.536ms；3600秒乱序一次补算4窗：254个事件/39.128ms。基线确认后仅执行1个错误窗口（68事件）并漏掉W1，不能把修复后的总量增加误称为单窗退化。SourceHealth/Summary资格分离为内存判断，不增加数据库调用；初始化复用首份健康报告，不额外读取远程Producer。该单社区采样不代表生产P95或100/1000社区容量。

[原始基线红测](review-r4-baseline-red.txt)和[最终聚焦绿测](review-r4-focused-green.txt)随证据提交；文本仅去除终端控制字符与末尾空行，私有目录保留原始字节日志、SHA256和候选补丁。红测后仅整理测试alias与扩展SQL telemetry输出，没有放宽断言。

空库完整后端：**3628 passed、0 failures、45 skipped、56 excluded**，共3729例，ExUnit644.4秒、进程650.818秒。固定pool5/max_cases4/ERL +S4:4；新增18例全部进入完整回归，skip/exclude及超时预算与基线一致。整个运行期间6个最终源文件SHA256一致。见[原始结束输出](review-r4-full-backend.txt)及[结构化结果](review-r4-validation.json)。

[环境实测](review-r4-runtime.json)：本任务运行始终停止，23个已分配端口无监听；registry字节、其他运行、所有环境登记及env文件集合与字节SHA均同初始。不启动应用或浏览器，不操作primary开发库。只重建并迁移本checkout登记的test库，保留供复验。

## 范围与恢复

只使用本checkout登记的secondary test库；开发库及primary不改，环境始终停止。执行综合回归前通过公开Dev Hub test drop/create/migrate建立空库，归属标记由公开入口核验。不改运行配置、端口、域名、分支或worktree；未启动浏览器/共享应用。

本轮无schema变更，回退两项代码不涉及迁移或原始Call数据转换。已经发布的Finding、Attempt和游标是事实记录，回退代码不会自动撤销；若回退需按具体受影响环境另行核对，不手工倒写状态制造恢复。100/1000社区规模基准、架构重构、新功能、其他模块整理及dev/Bun集成明确不在本轮。

## 本地交付

按共同投递前沿合同提交两项修复与回归，再归档当前指南和验收证据。每批检查明确路径、cached name-only/stat/check与完整patch，标准hooks执行。最终SHA及干净Git状态在全部提交后写入私有`r4-final-git-status.json`并在交付回复报告；不push。

代码提交：`2f31bc1a850d83a769f3a90270dc969882477312`（`feat(be): preserve MCP delivery frontiers across windows`），标准hooks通过；全部6个已提交源文件与待验清单逐一SHA256相同。当前指南及验收材料由本次第2笔提交归档。

第五轮复核更正：本轮Phoenix动态helper实际覆盖了共享模板的全部字段，原文“两端直接消费同一夹具”的验证力度表述过强。Worker生成验证及本轮业务测试结果仍对应当时版本；真正的Phoenix逐份直接消费合同验证由[第五轮修复](review-r5-fixes.md)补齐，不把历史证据冒称新版验证。
