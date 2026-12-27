# 公开 Post 资源订阅隔离验收

基线 `50516d4f0`，隔离迁移 [20261226012900](../../../backend/api/priv/repo/migrations/20261226012900_extend_subs_post_resources.exs)。范围为正常公开 Post 的新评论和解答变化，仅站内候选。现役社区关系沿用零范围。资源选择使用原逻辑实例和选项，原关系、条件、命中继续使用同一组表。Match 的唯一键包含条件、范围与原发生，代次仅参与原资格复核。

## 迁移演练

本地独立测试库 `groupher_62f78968_08s3_rehearsal_test`，恢复库 `groupher_62f78968_08s3_restore_test`。每次写入、迁移与恢复前在 `MIX_ENV=test` 检查 Repo 实际配置与本地直连端口。预置一个规则域、一条社区关系及对应条件和站内渠道。基线版本 20261226012400，备份 SHA256 为 `336c40cb8fb13d74614a311b7d742d4f7ff77d9c133540007684b8f1d8846c91`。

升级、回退、再升级以及独立恢复共 67.8 秒。三个受保护对象各一行，按原字段计算的指纹一致。新增一条资源选择后回退触发 P0001，版本保留 20261226012900，资源选择仍在。恢复目标的版本、行数和原字段指纹均与基线一致。

| 对象             | 原字段指纹                         |
| ---------------- | ---------------------------------- |
| Subscription     | `b876c0714d060569374bfa7ebbe61caf` |
| Condition        | `f2666ceb8737d27d015561ac9e9585d6` |
| ConditionChannel | `5e02e54e8bcc8c4d0f3cb90851508ae3` |

## 来源与分页

[来源用例](../../../backend/api/test/groupher_server/cms/communities/subscribe/post_resource_source_test.exs)两项通过，1.9 秒。两条评论的创建意图各有独立操作，重放复用原意图。删除后原评论失去可见性。采纳、替换、撤销以实际 Activity 判断，无变化命令没有新发生。审核中评论需要另验首次可见，创建意图本身不作为授权。

[范围夹具](../../../backend/api/test/groupher_server/cms/communities/subscribe/resource_scan_test.exs)一项通过，0.5 秒。七个子项按条件、代次、目标类型、目标和必要范围分四页。首批强制回滚后没有残留子项或续页，旧领取权拒绝，重领及重复交接稳定。最后一页完成后七项仍待交接，反序执行后全部完成。夹具使用有界编码样本，仅证实游标与工作身份，真实来源扫描仍须按索引分页。

首次可见、直接提及合并、真实资源 Match 与投递，以及私有成员原实例仍需联合验收。

## 首次可见与站内依据

基线 b27c52561，接入 #732 与 #743。显式开启 `post_resource_joint`、`post_comment_joint`、`post_publication_joint` 和 `subs_community_commands` 后，真实顶层评论创建或审核放行在首次可见事务内登记原扫描。范围锁和原规则域在文章准入前获取。原事件 ID 固定 Match 的 UUID 身份，十进制评论 ID 作为资源发生并传给 Messaging。原评论、直接角色、提及和订阅保留同一原时间及逻辑绑定，单项终止只撤回订阅理由。站内读、提及撤销与评论删除仍遵守原授权。其余来源保持关闭。

[真实资源回归](../../../backend/api/test/groupher_server/cms/communities/subscribe/post_resource_match_test.exs)在独立库迁至 12900 后，种子 24 运行 5 项通过，4.2 秒。直接角色先到和原订阅先到各确认一次。直接提及撤销后回落订阅，评论删除撤回。九名订阅者按 4、4、1 分页，后选不补收，撤销重订不复活旧资格。

[隔离成员资格](../../../backend/api/test/groupher_server/cms/communities/subscribe/private_membership_test.exs)按 #743 的成员实例和真实本人规则验证原发生与重入，1 项通过，1.0 秒。原 M1 终止，M2 只对新发生有效，当前成员查询单独取证。此证据未接入私有 Post 发生和历史消息读取。
