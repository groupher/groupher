# 后端完整回归记录

状态：最终验收仍在进行，尚不能标记全量通过。

| 轮次   | 运行条件                                                           | 耗时      | 实际结果                                                       | 后续                                                                                                                                                              |
| ------ | ------------------------------------------------------------------ | --------- | -------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 第一轮 | BE-08 重建后的隔离 test，pool 5，max_cases 4                       | 717.1 秒  | 3553/3557 通过；4 失败；45 skipped、56 excluded 为仓库既有标签 | 新鲜聚焦复现配置环境 fixture、Logs 文案 fixture、Findings coverage fixture；真实 workerd 启动证明全局随机 ID 初始化不合法，修为请求内惰性初始化，并验证失败清理。 |
| 第二轮 | 私有固定 Node 26.15.1/pnpm 12.25.1，隔离 test，pool 5，max_cases 4 | 1570.6 秒 | 3556/3558 通过；2 失败；45 skipped、56 excluded                | Cache 1 秒 TTL 在 sleep 800ms 后断言失败；独立文件 10/10 通过。OAuth E2E 的 System.cmd 在 60000ms 超时；此前新鲜聚焦真实 OAuth 通过，继续定位资源与进程清理。     |

第二轮主机负载已显著上升；22:19 快照 load average 为 116.21/75.20/64.68。此事实只解释复现条件，不替代失败修复或通过证据。未提高 timeout、未增加 skip、未放宽权限或覆盖资格。

新鲜聚焦：配置环境 fixture 修复独立 1/1，通过缺少生产 MONITOR_ENVIRONMENT 的负例仍拒绝；Logs/Findings fixture 两完整文件 13/13；真实 OAuth 与 FindingQuery 合并 5/5，22.3 秒。上述专项不冒充完整回归通过。

完整日志保留于任务 worktree `.playwright/monitor-v3/be08-full-backend.log` 和 `be08-full-backend-final.log`；日志中的真实行号及耗时供本地复查。最终通过轮次将在修复后追加。

## 第二轮后的聚焦修复

- Cache：10/10，1.3 秒；独立受监督 Cachex pool 与唯一 key，仍断言 Helper 的 `expire_sec: 1` 实际形成 1000ms 元数据、立即读取、正式 `persist` 的未过期边界与 `expire_at` 过去时刻的真实缺失。局部 `ERL_FLAGS='+S 4:4'`，未增加 TTL、timeout 或 skip。已本地提交 `1965fd7db`。
- 采集不可用与样本缺口：真实公共 scan 的 12 项通过，2.0 秒；分别显示 `collection_unavailable` / `sample_coverage_incomplete`，普通查询异常仍为 `query_failed`。先前成功窗口、有效性、分组 ledger 与 Finding 保持原值，失败尝试不伪装为健康。
- 提交前发现锁等待可跨过期限，正在补充获锁后的实际时间核验及两独立连接回归，不能把前述12项当作该边界已验证。

## 第三轮与全库重建

第三轮使用此前全量执行后的测试库，虽然启动前Monitor十二表为零，但未声称整个业务库新建。该轮在 `PublicCacheTest` 第251行的全库健康断言出现 `:degraded`/`:ok` 差异。该API读取整张缓存失效表，不能从Monitor零行推断它无积压；未直接取证具体历史行，因此不能断言某一行就是根因。该轮已中止，完整原日志保留 `be08-full-backend-third.log`，不计为通过。

在浏览器重启窗口公开停止secondary Hub，使用 `pnpm devhub db drop/create/migrate --target test` 重新创建整个获准测试库；归属仍是worktree `f9fb3a1bf91ac25b`，未操作dev。完整887迁移执行成功、warnings为空。随后原样运行 `public_cache_test.exs:251`，1/1通过，1.4秒，11项按位置筛选排除。生产PublicCache与原测试均未为此修改。

全库重建后的最终完整轮次使用私有Node/pnpm、`ERL_FLAGS='+S 4:4'`、pool5、max_cases4；日志 `be08-full-backend-clean-final.log`，结果待本轮结束后填写。此次重跑由实际新失败与全库状态复核触发，不是为追加可选证据重复已经通过的完整回归。
