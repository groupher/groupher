# BE08 独立副本B与恢复演练

状态：副本B升级、回退保护、真实恢复和最终空test已验证；全量后端回归由主代理另行登记，不以此报告冒充完整交付。

## 来源与边界

唯一目标为本任务已登记test库`groupher_groupher_f9fb3a1b_f9fb3a1bf91ac25b_test`，127.0.0.1:5432；dev保持原数据供原型，不执行迁移、清表或恢复。副本B直接从不可变`pre-v3.dump`恢复，SHA256为`609e6a8c3ae464df354a8907c8959f1fbdaef5e68e49ca2cbe3b643a86e659b8`，未从已升级dev复制。备份原件未改。

B恢复基线869个迁移、Observer11表。全部迁移来源版本及SHA记录于[机器证据](be08-migration-rehearsal.json)。基线、升级、回退保护处及再次恢复catalog分别见同目录`be08-b-before/after/down-protected/restored.json`。

## 升级与真实回放

以`DB_POOL_SIZE=2 MIX_ENV=test mix ecto.migrate --no-compile --pool-size 2 --to 20261218000700`执行最终18条迁移至887。原11表全部原列、行数与内容指纹保持；只逆向规范两项既定转换：Findings.source community→logs，Logs http_request_id→request_id。数据库变更没有掩盖其他列变化，最终12张Monitor表无旧领域catalog对象。

fresh副本B复现ScopesTest原始失败：3项中2通过，line61预期1个MCP发现但实际0。只在历史Call夹具的window增加受控coverage函数后3/3通过，2.1秒；未修改生产资格规则。独立Producer/Collector健康测试负责真实不可用条件，不把受控函数冒充端到端覆盖。

API字段、Usage预留/结算、HTTP与执行事实、Stats、Detector持久化和GraphQL Stats共7文件40项通过，7.9秒。API100k专项随后独占test执行1/1通过，47.2秒，未截断refs及detected snapshots；内存/存储/时延代价见[回放与规模证据](plug-stats-replay.md)。所有test进程退出后才开始回退。

## 回退及恢复

真实执行`ecto.rollback --no-compile --pool-size 2 --to 20261214001100`。V3 007→001及Meter迁移共8条成功反向执行，剩879条。历史20261217000600明确拒绝原地回退，错误为`Observer V2 cannot be rolled back in place. Restore a verified pre-upgrade backup.`；005也有相同合同。未修改历史迁移或伪造完整down869。保护停止处原11表全部原列指纹仍匹配。

按项目公开安全门，数据库drop要求registered Hub停止。第一次运行Hub仍在时drop被明确拒绝；恢复脚本当时缺少失败即停，随后restore尝试在首条CREATE SCHEMA accounts因已存在而立即拒绝，未执行内容恢复。该次不是成功证据，日志明确保留为受阻尝试。随后改为每步check=True、空库校验、固定目标/备份SHA校验。

主代理授予本任务secondary短时停机窗口后，公开down并等待run与全部22个已分配端口实际释放，其他环境run及environment逐值未变。仅公开drop/create本任务test；空库确认后从同一原始dump实际pg_restore成功，2.548秒。完整schema_migrations版本列表精确回到869、原11表集合及全部原列/行数/指纹完全一致。真实恢复包括数据与schema，未将仅创建备份或文件存在视为恢复成功。

## 最终回归准备

再次公开drop/create空test，完整887迁移执行29.339秒，逐项版本列表与全部迁移文件一致；12张Monitor表全0行，见`be08-empty-final.json`。已归还主代理最终全后端一次回归窗口。API代理在40项回放后新增MCP Collector插桩，最终测试须先编译test build再验，不以dev编译或旧no-compile回放覆盖新代码。

DevHub停机期间的5秒强退和共享锁问题已单独修复，见[停机恢复记录](dev-hub-shutdown-recovery.md)。CLI退出期限保留10秒、startup30秒；删除别名采用最多4并发/allSettled，归属预查/跨Hub锁/后置核验均保留。未提高timeout制造通过。

临时原始日志位于`.playwright/monitor-v3/be08-b-*.log`、`be08-empty-*.log`；SQL数据转储和含claim的registry不提交。完整后端、FE联合场景、生产部署以progress及最终交付记录为准。

## 当前环境交接

最终空test已归还主代理。公开up在默认30秒预算内成功，role=secondary/mode=full/apiVersion=1，instanceId为8b0b6fbe-72e5-4e14-adbf-e9462e886c29。主代理为最后MCP/Summary源码批次要求暂缓Phoenix/dash，已遵守，未启动产品链。Hub ready不代表产品服务ready。

额外只读负例确认：不存在Observer schema时catalog-audit必须拒绝“baseline preserved”，而不是对空集合给出成功。本轮补了基线全部表必须存在断言；该负例按预期失败，真实恢复及最终空库正例已通过。25项审查的分层证据与FE待验条件见[审查索引](review-evidence-index.md)。

## 全套失败中的纯配置夹具归因

最终全套运行期间，`production_service_auth_config_test.exs`因新增生产MONITOR_ENVIRONMENT约定而失败。使用独立新BEAM进程`MIX_ENV=test mix run --no-start --no-compile`，只执行ExUnit.start及require该文件，不载入test_helper、不启动Application/Repo，仍复现相同RuntimeError，证明与副本数据/污染无关。

只在该测试fixture的环境快照keys加入MONITOR_ENVIRONMENT，setup赋明确production-test；现有on_exit逐项恢复原值，未改runtime guard。纯文件随后1/1通过0.06秒。额外临时纯ExUnit反例在确认Repo/Application未启动后删除该变量，仍正确拒绝生产配置，生产缺失保护保持有效。日志为`be08-production-config-before/after.log`、`be08-production-monitor-guard.log`。此聚焦通过不冒充最终全套重跑。

## 第一轮完整后端与另外两项fresh归因

第一轮从887空test启动的完整后端结果为3553/3557通过，4失败，717.1秒（另45 skipped、56 excluded）；不能将该轮报告为全绿。除上文纯配置fixture外，OAuth超时由API代理独立定位；Ticket Feedback与Community Findings两失败先在再次公开重建、全887迁移、12张Monitor表全空的fresh test原样聚焦，0/2，同一断言位置复现，4.2秒。

只修改两处测试合同：Feedback期望日志前缀从旧diagnostic event改为当前Ticket feedback log，reason_type及private-value不泄漏断言完整保留；Community Findings的历史Log扫描明确注入受控coverage，发现结果、跨社区、按人权限、snapshot与证据断言均保留。两个完整文件随后13/13通过，13.9秒；无生产代码修改或超时上调。

该fresh窗口经主代理及前端明确授权，只公开down本任务secondary、重建test、全887迁移、公开up再start dash。其他环境登记、dev内容、seed run及浏览器profiles保持。恢复后Dash/Auth/Phoenix/AssetsHub/dev-gateway全running，规范HTTPS Dash /health实测200/status ok，已交还服务控制权。日志为`be08-final-focus-*.log/json`及`be08-two-fixtures-before/after.log`。最后完整后端重跑仍由主代理统一安排，不以13项焦点或此前专项通过替代。
