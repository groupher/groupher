# 第三轮：Observer 非对齐 MCP 调度进度升级

基线 `c736180f4`。旧 Observer Job 使用实际 UTC 秒作为日窗结束，因此成功结束可以是10:00:17。新15分钟计算窗不能将这个真实成功时间向下取整后继续发布，也不能沿旧相位每次加900秒。

## 先红后绿边界

`mcp_scheduler_upgrade_round3_test.exs` 在真实Repo迁移Runner事务中执行旧0002.down，向Observer schema写入非对齐的成功状态与人工Ignored/version7问题及固定证据，再执行旧0002.up和新增调度迁移，调用真正的 `Jobs.McpFindings.perform_at`。覆盖平台旧人工证据和社区游标超出当前latest的保护。

最终真实业务红保存在`.playwright/monitor-v3/r3-upgrade-true-red.log`：1通过/1失败，实际 `completed_until=2026-12-20T03:15:17Z`，期望闭窗 `03:15:00Z`，证明旧相位递归越过latest17秒。此前默认参数和夹具变量编译失败不作为业务红。健康信号使用现有真实Job测试的Collector/Producer协议夹具，没有注入detector coverage。

## 当前目标合同

新增 `20261220000100_monitor_mcp_scheduler_cursor.exs`，只增加独立 `scheduler_until`（数据库timestamptz，Ecto utc_datetime）。仅对MCP且游标NULL的State，分别对每项attempt/completed的until及其cutoff派生边界：cutoff已知时普通UTC向上对齐；cutoff未知时必须严格越过原until（非齐ceil、已齐加900秒）。最后取两个边界的max，避免未知旧completed将更晚且cutoff已知的重试窗也额外跳过。空进度仍为NULL。已知cutoff的已对齐时间保持不变，不制造未知cutoff事实。

迁移读取实际微秒精度并计算边界，保留历史completed_from/until/ingested_before、succeeded_at、attempt与人工/证据快照。NULL条件更新不覆盖已被其他执行者初始化的游标。down仅移除新增的派生调度列，不改历史事实。

运行时由McpScheduler统一处理当前writer的成功进度与游标同步、scope首次实际Call定位、原窗修订及有界追平。游标超过latest时不扫描未来；CAS推进必须匹配本次真实发布身份/窗口/cutoff，旧任务不能倒退新游标。最多4个窗口的既有预算不变，无版本判断或legacy fallback。

升级测试在迁移后核对旧成功事实原样、ceil游标正确，真实Job后进度落到canonical闭窗，Ignored/version7及原引用/元数据/数量保持，实际Evidence返回原始成员。最终空库完整回归3610/0、原始dump890全序列升级及实际Job读回均已通过，见[第三轮验收](review-r3-fixes.md)。

## 原始dump读回暴露的NULL cutoff边界

原始dump完整890升级后的真实Job读回发现：旧Observer已有对齐completed_until，但后续历史迁移新增的completed_ingested_before仍NULL。最初单位夹具错误补了一个旧时代没有保存的cutoff，漏掉此场景。该缺口已改为真实Observer数据NULL，新增completed/attempt两条升级→Job回归，`r3-upgrade-null-cutoff-red.log`实际2失败/2通过，两条都在Attempt保护中触发DateTime.compare(nil, datetime)，不把它误归类为基础设施故障。

修复仅在新迁移派生游标中处理未知事实，不改通用Attempt保护、不在运行时识别旧版本。新增mixed case确保旧completed未知cutoff但更晚attempt已知时，只取各自派生边界max。迁移前后NULL保留，之后只有真正执行的新Job才能写入新的已知成功cutoff。

NULL边界最终专项：`r3-upgrade-null-cutoff-green.log` **5/5通过，2.5秒**，含原有非齐/超latest、completed cutoff NULL、attempt cutoff NULL、mixed已知/未知进度。此结果证明当前新迁移与真实Job路径；真实原始dump已重新完成890升级与Job读回，随后恢复869指纹一致；最终空库全后端3610/0通过。
