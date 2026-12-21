# Monitor V3 第三轮 Review 修复

状态：5项修复、先红后绿、真实旧库升级恢复、空库完整回归及原生浏览器全部通过，分3笔本地提交归档，不push。

基线`c736180f4081a1d7ebda0329c49cb9a3cd34bd12`，分支`dude/monitor-v3`，沿用已授权独立worktree。不改主工作区，不push。Review来源为`codex://threads/01a28821-0618-7923-b601-5cbd9a5c1a36`第三轮，覆盖连续窗口、新社区首批全部迟到和真实Observer升级。

## 修复与真实回归

| 项目                     | 当前行为及证据                                                                                                                                                                                                         |
| ------------------------ | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| P1-01 历史采集失败卡住   | 区分完整、暂时pending及永久不可补证；旧窗collection_failed、attribution_unavailable、health_history_truncated保持unavailable并允许推进，W2 pending仍停，健康后W2命中、W3保留。见[调度证据](review-r3-mcp-scheduler.md) |
| P1-02 新社区全部迟到     | 发现范围与30天留存一致，无State按实际最早可信Call定位闭窗；900秒与26小时两档实际Job得到Global/Community一致Finding和Evidence                                                                                           |
| P1-03 旧非齐调度数据     | 独立scheduler_until，不更改旧completed/attempt/人工与证据事实；已知cutoff普通ceil、未知cutoff严格下一闭窗，每项求bound再max；不超过latest，不增加运行时旧格式分支。见[升级证据](review-round3-scheduler-upgrade.md)    |
| P2-01 Logs恢复后不足复活 | 当前生命周期inactive持续排除旧未决身份，同窗仍从窗口前基线重算；真实hit→recovered→insufficient→B→B确认链不复活A。见[健康与留存](review-round3-health.md)                                                               |
| P2-02 MCP部分过期无提示  | 900秒真实窗口跨now-30d：20固定成员中4过期、16可读，原始/recurrence及GraphQL expired均true；complete仍表达原成员资格，旧first_seen但20均可读的反例不误报                                                                |

另补当前公开`Monitor.finding_scan`先前进后Job接管的实际回归。调度按现有cursor与实际attempt/completed同步，CAS绑定旧cursor、窗口和成功cutoff，旧任务不能倒退；同秒重试的内部cutoff单调生成新修订，不让暂时不可用结果因相同秒截止永久stale。每范围/Detector仍最多4窗，不改触发阈值、Attempt期限或发布原子保护。

## 先红后绿与版本边界

- `r3-health-red.log`的Logs active断言为业务红；MCP首次duration_ms缺失为夹具错误，不算复现。修正后`r3-retention-red.log`明确expired=false的业务红；后续仅修recurrence配对字段，并把宽窗口收紧为实际900秒，原始/recurrence与全可读反例进入联合验证。
- `r3-job-red.log`旧6通过、新5全部业务失败。追加公开writer交接也真实失败；最终`r3-job-focused-green.log`12/12、2.3秒，保留原失败断言。
- 升级早期语法/未完成编辑错误不算业务红。`r3-upgrade-true-red.log`明确真实Job将旧偏移17秒带到latest之后。最初修复经联合检查通过后，实际原始备份Job又发现旧aligned进度的cutoff为NULL会导致DateTime.compare异常；新增`r3-upgrade-null-cutoff-red.log`两条真实崩溃，再修迁移，`r3-upgrade-null-cutoff-green.log`5/5、2.5秒，包括mixed未知旧completed与更晚known attempt不跳重试窗。
- 成熟Monitor、GraphQL范围与performance共172/172、78.6秒；运行时代码与最终版本一致。其后仅新增NULL迁移分支及升级测试，由5项升级专项、真实备份重演和最终全库覆盖，不把172项冒称包含追加3例。
- 前端既有9文件45/45、6.12秒。未改变SDL、选集或公开类型；领域GraphQL回归验证两种证据标志。Node文档、Context、timeout、返回形状和dev-fixture检查通过；模块style、Raw SQL与wrapped do检查通过。两处机械do/end整理的AST等价证明保留于忽略目录，未改变业务。

## 原始备份与恢复

唯一目标为登记test库`groupher_groupher_f9fb3a1b_f9fb3a1bf91ac25b_test`；dev/primary保持隔离。原始`pre-v3.dump` SHA256 `609e6a8c3ae464df354a8907c8959f1fbdaef5e68e49ca2cbe3b643a86e659b8`。

真实869→887先核对全部原列指纹，再升级890。实际原始4条Finding（2 MCP、2 Logs）、6条State和82条Call的Evidence读回后，对每个MCP环境执行当前Job：游标齐UTC900秒、不超过latest，原人工状态/版本/数量/固定引用及metadata不变。初轮NULL失败和私有runner默认20连接导致的连接耗尽日志归档`r3-first-upgrade-failed/`；改私有runner pool2并修迁移后，从同一原始备份重新恢复升级，实际Job全部通过，不靠重复已登记迁移掩盖问题。

随后公开drop/create、恢复同一原始备份至869，schema/全部原列指纹一致；再建空890，12个Monitor表全0，供唯一最终完整后端回归。执行步骤与耗时保留`r3-rehearsal-result.json`，失败历史不删除。回退派生字段不改变旧事实，完整旧版本恢复仍使用已核验备份。

## SQL与边界

真实完整Job（Global和一个Community、各两个Detector、包含事务与CAS）4窗追平254个SQL事件/51.544ms；原窗134个事件/25.572及25.954ms。Fixture准备不计入。该单社区受控结果不代表生产P95或100/1000历史社区规模表现；本轮明确保持规模基准非阻断，不扩大重构或开启严格预算。

## 最终交付

最终空890完整后端：**3610 passed、0 failures、45 skipped、56 excluded**，ExUnit1011.0秒、进程1022.521秒，pool5/max_cases4/ERL +S4:4；源文件指纹始终一致。相对上一轮新增13项全部进入完整回归，skip/exclude、阈值和timeout没有放宽。两个performance用例已在172项专项显式执行，不重复计入默认全库。新增数据库列命名实测通过。

原生浏览器**同批9/9通过、295.687秒**，结束后实际workspace指纹与计划一致。19步独立新run外部准备314.815秒单列，不冒称默认240秒worker准备路径通过。FE9文件45/45、6.12秒，4张实际截图亲检。见[浏览器证据](review-r3-browser.md)。

[恢复实测](review-r3-runtime-restoration.json)：公开preview/apply、browsers-clean、close4用户和down成功；本任务registry无run、23个端口无监听，其他运行及primary完整状态/URL相同，env文件集合及字节SHA全同初始。独立dev/test、worktree和私有证据保留。

源码按Logs连续状态、MCP调度/升级/留存分2笔，当前指南与证据由本次第3笔归档。每批明确路径暂存，检查name-only/stat/check与完整patch，使用标准hooks；9个最终已提交源文件均与验证清单逐一SHA匹配。首次Git提交遇瞬时index.lock拒绝，检查锁已自动消失且范围完整后重试，未删锁或替换索引。

| SHA         | 范围                                                            |
| ----------- | --------------------------------------------------------------- |
| `edf44b002` | feat(be): keep recovered log identities inactive across windows |
| `1f1bddb40` | feat(be): recover MCP scheduling and partial retention safely   |
| 本次提交    | 第三轮验收证据与现行指南                                        |

最终3笔完整SHA、空Git状态和所有9源文件匹配证明在全部提交后写入私有`r3-final-git-status.json`，并在最终回复报告。完整结构化结果见[验证汇总](review-r3-validation.json)、[迁移演练](review-r3-migration-rehearsal.json)。

不部署、不push、不创建PR或合并。100/1000历史社区规模基准仍是明确非阻断后续项，未冒称生产拓扑或容量校准完成。
