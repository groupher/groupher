# E6.1 定向恢复与管理复核

基线 a4a38e597。仅在隔离构建进行管理验证。领域保留原意图、队列、尝试及失败代次。当前没有新增生产调用方、外发凭据、通用 EventHub 执行入口或用户页面。

## 受控入口

[定向管理权限](../../../backend/api/lib/groupher_server/cms/outbox/directed_authority.ex)检验当前浏览器凭据、会话时效、root 和显式领域动作清单。主体使用 user_id、session_ref 和 token。管理操作在原行锁内重验，审计人由服务器派生，默认关闭。禁止把认证材料或领域私有输入写入诊断结果。

- [CMS 原失败](../../../backend/api/lib/groupher_server/cms/outbox/recovery.ex)由 CMS.directed_recovery_state/3 在调用方事务内按领域、原事件和主体查询。有效持久凭据只返回 id、generation、status。Asset 仅限定向软删除，Review 仅限定向审核请求，Press 仅限冻结配置失效。
- CMS.retry_directed_event/2 接收 owner、event_id、generation、operation_ref、reason 和显式主体。只允许已确认的失败及原目标。重投与原 Worker 唤醒和重投记录同事务，重放须匹配操作、身份和原因。原业务键不变。保留现役 CMS 手工重投入口。
- [CDN 失效](../../../backend/api/lib/groupher_server/public_cache/directed.ex)由 PublicCache.directed_recovery_state/2 在调用方事务内查询。仅核对社区展示失效。当前目标、区域、标签、原来源和激活任务均需核对。终态限流沿用供应商退避和抖动，冷却期内不可重提。attempts 为原失效行的尝试计数，暂无独立人工重投记录。

## 恢复边界

[Press 复核](../../../backend/api/lib/groupher_server/cms/press/effects.ex)拒绝未经证实的目标变化、缺失或禁用目标。审核已进入运行态时不重新登记。外部结果未知、过期租约或已冻结尝试不自动重投。工作交接后只由原领域恢复，禁止重放已确认 WorkItem。已知拒绝、原目标失配和未知结果分开记录。真实受理对账、长期保留与清理、CDN 管理处置凭据、过期上传、其他供应商账户及 Email 由对应 owner 另验。

## 验收

[管理回归](../../../backend/api/test/groupher_server/cms/outbox_directed_management_test.exs)使用专属测试库和本地替身。无真实供应商请求。按实际 CMS 事务执行查询和重投，检查权限撤销、已冻结结果、原对象漂移、限流和操作重放。

在 backend/api 运行：

```sh
MIX_ENV=test mix test ./test/groupher_server/cms/assets/provider_failure_test.exs ./test/groupher_server/cms/review_recovery_test.exs ./test/groupher_server/cms/press/invalidation_test.exs ./test/groupher_server/cms/outbox_schedule_check_test.exs ./test/groupher_server/cms/outbox_recovery_test.exs ./test/groupher_server/public_cache/directed_test.exs ./test/groupher_server/cms/outbox_directed_management_test.exs ./test/groupher_server/public_cache/cloudflare_rate_limit_test.exs --seed 101730
```

专属库八组回归 63 项通过，0 失败，5.4 秒。修正代次校验匹配后，以独立源码归档和新库 groupher_meh02_cb917718ca377113_e61_test 聚焦复验管理重投，1 项通过，0.8 秒。dev 编译和两项 CMS 管线通过，未解析调用为零。

原始 SQL 单次采样，隔离管理重投用例 1 项通过，0.9 秒。SqlCapture 两个窗口均 collected，未归属为零。含首次准备开销，排除事务控制。Press 状态核对 8 条业务 SQL，16613 μs。管理重投 18 条，11145 μs，包含锁内授权、原目标、重投记录和 Job。
