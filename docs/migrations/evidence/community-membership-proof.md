# ACL-01 / ACL-02 与 S2.4 成员证明前置

基线 b558821c5。CMS 持有隔离证明。面向用户的隐藏语义只涉及管理员与创建者。普通成员没有现役加入、退出或私有发布入口。隔离验证独立于产品配置、真实授权和渠道接管。

## 隔离接口

仅测试构建且显式启用 isolated_membership_proof。受信调用方在 Repo.transact_result 内调用，错误须回滚。先锁社区和生命周期，核对稳定 ref。开域和变更核对创建者、当前 lord 行与 Gate 更新权限，保留操作人、权限行及修订。没有授权的调用拒绝。公开读 Gate 只约束当前资源可读性。

[CMS 内部命令](../../../backend/api/lib/groupher_server/cms/communities/membership_proof.ex)使用 open_in_transaction/2 显式建立域。change_in_transaction/5 接收社区、操作人、操作与分步 UUID、原边界及动作。加入产生正整数实例，退出引用同人同域原实例，发生只记来源 UUID 和边界。按社区、操作、分步重放完整意图，冲突拒绝。同一来源跨域各自记账，先后顺序只由持锁边界决定。

[CMS 门面](../../../backend/api/lib/groupher_server/cms.ex)仅向隔离消费方暴露以下读取方法。一次最多 100 个不同用户，结果只在同一事务中有效。

- discover_isolated_memberships/3 按来源和用户列表查发生时的实例。保留原实例及来源身份，缺少来源拒绝。
- verify_isolated_memberships/3 传入用户到原实例的映射。只有 eligible 可进入后续核验。terminated 为原实例终止，unavailable 表示当前不可见，unverified 表示凭据不符，not_member 表示发生时无成员。
- current_isolated_memberships/2 只验当前成员条件。已确认历史还需核对原收件人、交付凭据和当前资源。首次投递不能改用该入口。

## 未覆盖入口

来源仍需接真实发布、选版、绑定连续性和目标权限。社区搜索、列表、详情、镜像、评论、标签、附件、缓存、GraphQL、SSR 与 Widget 仍按原规则运行。Subs 选择、分页、匹配、补扫、撤销，Messaging 详情、摘要、定位、已读、邮件、重试和清理均待接线。停流修复、权限变化后的缓存与索引清理、历史重读和真实私有来源需另验。

持久凭据只保存域、用户与操作标识及边界。无隐私内容、供应商载荷或用户资料副本。迁移拒绝删除已存在的证明。清理须先核对在途消费、撤销和历史依赖，单独签认保留期和隐私处理。隔离夹具的定向清理仅用于测试数据。

## 复验

b496 专属库 groupher_groupher_cb917718_cb917718ca377113_test。先核实 Repo.config，迁移 20261226012700 空表 up、down、up 通过。事务内插入域凭据后，down 拒绝，回滚后按本轮 ref 复查无残留。使用本树依赖和测试构建缓存，dev 静态管线在独立归档中执行。

```sh
MIX_ENV=test TEST_REF_ISOLATED=1 mix test ./test/groupher_server/cms/communities/membership_proof_test.exs ./test/groupher_server/cms/communities/membership_proof_concurrency_test.exs --seed 12700
```

8 项通过，2.2 秒。三项独立连接测试用 pg_blocking_pids 核对真实等待。覆盖同人并发加入、旧资格迟到及退出回滚。同事务反序消费验证先后只依赖边界，缺证、跨域借用、权限撤销和临时不可见均有反例。

单次 SqlCapture 采样，1 项通过，1.5 秒。九个窗口均 collected，未归属为零。业务 SQL 排除事务控制，包含首次准备开销。核验包含社区、生命周期、域锁、发生凭据、成员区间和当前 Gate。

| 窗口         | 业务 SQL |    μs |
| ------------ | -------: | ----: |
| 首次加入     |       16 | 12745 |
| 第一次发生   |       14 |  3948 |
| 退出         |       14 |  5630 |
| 重入         |       16 |  4317 |
| 第二次发生   |       14 |  4102 |
| 原加入重放   |       11 |  1920 |
| 新实例复核   |        6 |  1406 |
| 旧实例复核   |        6 |  1149 |
| 错配实例复核 |        6 |  1166 |
