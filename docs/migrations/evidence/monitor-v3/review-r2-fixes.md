# Monitor V3 第二轮 Review 修复

后续第三轮核验发现新的连续状态与升级边界，当前最终结论见[第三轮修复](review-r3-fixes.md)；本文件保留第二轮阶段性证据。

状态：5项修复、先红后绿、升级恢复与完整联合回归均已通过，按5笔本地提交归档，不push。本文只记录本轮新证据，不以第一轮已通过结果代替本轮验收。

Review来源：`codex://threads/01a28821-0618-7923-b601-5cbd9a5c1a36`。基线`324725cbe9a715c6da7f32f9264b100b16ac26c7`，沿用`dude/monitor-v3`及已授权的独立worktree。用户要求每项先复现再修复，串联真实Repo、Job、Lifecycle、Evidence，覆盖跨窗口、跨留存和存量升级；分批本地提交，不push。

## 缺陷与修复边界

| 项目  | 原始问题                                                 | 当前合同及回归入口                                                                                                                                                    |
| ----- | -------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| P1-01 | Logs历史引用过留存后压制新失败，或新失败恢复误关闭旧未知 | 私有outstanding保存尚需权威核验的身份，与固定证据和原始留存分开；`findings_test.exs`覆盖Command/Ticket A→B、明确恢复、未知、回执过期及同窗修订                        |
| P1-02 | Observer旧MCP样例被新Evidence误当完整成员                | 新迁移标记原始、复发与两组DetectorState嵌套快照；`mcp_evidence_upgrade_test.exs`真实旧schema→新迁移→Evidence，`evidenceComplete`与`evidenceExpired`分开               |
| P1-03 | 固定15分钟Job永久漏掉跨窗迟到记录                        | 最近窗revision、查询前水位、有界4窗升序追平；真实Job覆盖healthy不足/pending、恢复、Collector重启及超过一天无Finding社区，见[MCP调度](review-r2-mcp-scheduler.md)      |
| P2-01 | 正常5分钟API Cron周期内约60%时间误报stale                | 以完成窗口计算下一新窗口的迟到边界、实际Cron tick及共享Attempt预算；`api_freshness_review_test.exs`三周期真实Job→Lifecycle→Evidence、漏调度与迟重试，以及Cron配置变化 |
| P2-02 | 检测使用历史A但Evidence被当前window.from裁掉             | 固定refs决定成员，保留环境/社区/留存/截止约束；`findings_test.exs`实际Evidence读出窗外A并拒绝跨社区                                                                   |

新数据迁移为`20261219000100`和`20261219000200`，不改写历史文件，不增加运行时旧接口适配。不从当前MCP调用重新拼造历史完整成员；Logs无法还原身份时显式unknown。人工处置与业务恢复分别保留。

## 先红后绿

最初`r2-initial-red.log`共26项、7失败：Logs四项和MCP跨窗Job两项为业务失败；MCP升级一项最初是夹具事务错误，不能算业务复现。该夹具经过显式Repo事务、正确时间精度与可缺省环境恢复后，`r2-mcp-true-upgrade-red.log`明确得到旧样例缺incomplete标记的业务红；复发Reopen再单独复现标记丢失。实际迁移及重开修复18项专项通过，随后最终162项综合组覆盖补强后的人工version/active与6refs正例。

API首个夹具使用非受支持operation_type时返回unavailable，亦不算业务复现；修正为真实支持的`query.analysis_trends_overview`后，`r2-api-freshness-red.log`明确在正常Cron周期的有效性断言得到stale。首轮修复回放API与MCP Job合计7项通过。最终Monitor及GraphQL范围组162/162通过，包含两个performance用例、API三周期/配置变化、两个真实迁移Runner及6refs完整正例，60.4秒。Logs最终独立组24/24通过，5.8秒；不与162组重复加总。

## 数据与恢复约束

仅使用已登记本任务test数据库`groupher_groupher_f9fb3a1b_f9fb3a1bf91ac25b_test`，与dev及primary分离。原始备份`pre-v3.dump`的SHA256为`609e6a8c3ae464df354a8907c8959f1fbdaef5e68e49ca2cbe3b643a86e659b8`。公开Dev Hub数据库入口要求本任务环境stopped；不绕过安全门。

原始Observer869迁移先升级至第一轮887并核对原始列指纹，再执行本轮两次数据迁移至889；实际Evidence读回后，从同一原始备份真实恢复869并比对schema与数据指纹。最后公开重建空test889供最终完整回归。恢复数据迁移须恢复已核验备份，不能靠代码回退删除已保存的未决身份或完整性标记。

本轮实际升级、Evidence读回、恢复及最终空库均已通过，步骤耗时见[迁移证据](review-r2-migration-rehearsal.json)。原始4条Finding、6条DetectorState及82条MCP调用保留；新标记生效。首次脚本把PGPASSWORD错误继承给公开CLI与Mix，两处安全门在变更前拒绝；移除覆盖后核对仍为869并原地续跑，未绕过检查。

## 当前综合验证

- 前端Monitor与MCP Insights共9文件45/45通过，11.87秒。初次误用Dash Vite配置只产生启动错误，不算产品失败；改用项目Core Vitest配置后真实执行全部断言。
- SDL导出、codegen、Core/Dash TypeScript、GraphQL contract及79文档生成合同检查通过。
- 文档coverage、Context边界及后续7项Node静态门禁均通过。最初完整`docs:check`失败历史保留；修复后只补跑失败组件，不冒称完整命令重复全绿。Scheduler局部计数命名为windows_remaining避免超时规则误分类；Seed使用标准Ecto import/from DSL，未修改scanner或增加豁免。
- Raw SQL增量检查通过，Elixir模块style通过；wrapped inline do为0。3文件机械do/end整理的AST去除位置元数据后完全相同，见[等价证明](review-r2-style-equivalence.json)。测试alias按项目层次整理，最终完整回归使用整理后的源码清单。
- 真实MCP Job原窗revision含global/community两规则为126次数据库事件、19.330/19.712ms；有界4窗追平196次、53.716ms，包含事务事件，不是单规则成本或生产P95。完整分布见[MCP调度](review-r2-mcp-scheduler.md)。API新鲜度计算仅读取调度配置，不增加数据库查询。
- 100k固定夹具Stats 4 SQL/487.514ms、两桶5 SQL/828.584ms，三次发布1.797/6.448/16.033秒；Finding约14MB、baseline约15.8MB，50条Evidence响应49,815字节。本地受控测量，不启用严格性能预算或冒称生产校准。

源码基线及逐文件SHA256为忽略目录`r2-candidate-source.json`，完整含新增文件补丁为`r2-candidate.patch`；原始失败与绿日志均保留。

## 最终交付

最终空test889完整回归：**3597 passed、0 failures、45 skipped、56 excluded**，ExUnit 910.9秒、进程墙钟960.583秒，pool5/max_cases4/ERL +S4:4。源码指纹从开始到结束一致；skip/exclude、timeout及预算未放宽。既有测试warning保留，生产`compile --warnings-as-errors`最终通过。两个performance用例已在162项专项显式运行，不在默认全库重复计数。

原生浏览器**同批9/9通过**，230.501秒，report status0、无workspace drift；外部19步骤独立新run准备251.498秒单列，不冒称默认240秒worker准备路径通过。真实旧MCP问题显示12 calls及历史证据不完整提示，root亦亲检该截图。原始启动超时保留，同公开入口相同预算重试成功。见[浏览器记录](review-r2-browser.md)。

[运行恢复](review-r2-runtime-restoration.json)：公开cleanup、browsers-clean、close4用户、down均通过；owned registry无run、23端口无监听，其他运行、primary状态/URL与env字节SHA均完全一致。独立dev/test和私有证据保留。

分批提交按Logs身份/证据、MCP调度/完整性、API新鲜度、前端提示、证据归档分为5笔。每批暂存明确路径并核对name-only/stat/check及已验源码SHA，使用标准hooks；前两批SDL分别暂存Logs和MCP字段，未混入无关差异。源码4笔已提交，验收证据随本次第5笔归档。新增14项进入完整回归，没有新增skip/exclude或提高timeout。所有38个已验源文件在标准hooks后逐一SHA256复核相同。

| SHA         | 范围                                                                  |
| ----------- | --------------------------------------------------------------------- |
| `d9865cb56` | feat(be): preserve outstanding log identities and historical evidence |
| `fc6faa389` | feat(be): catch up MCP windows and qualify historical evidence        |
| `6bf0c74ec` | feat(be): derive API freshness from the configured Cron               |
| `971eb129b` | feat(fe): show incomplete Monitor evidence                            |
| 本次提交    | 第二轮验收证据及当前指南                                              |

最后归档SHA和完整5笔清单、空Git状态在全部提交后写入私有`r2-final-git-status.json`，并在最终回复报告。

本轮不部署，不push，不创建PR或合并。生产拓扑与实际流量参数校准仍不在本轮范围。
