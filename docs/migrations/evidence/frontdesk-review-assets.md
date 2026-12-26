# F4 · 审核与资产取证

[迁移计划](../frontdesk-project-search.md)的 F4 验证使用同一份正文对照两种用途。[回归夹具](../../../backend/api/test/groupher_server/cms/assets/front_desk_review_evidence_test.exs)覆盖重复图片、正文和代码路径、附件、失效资源、其他社区、显式引用和外部 URL。

| 入口                 | 取证规则                                                                                                                                                                                                 |
| -------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| WorkingCopy          | `FrontDesk.project/2` 的 `:asset_refs` 保留节点顺序、重复位置和用途。显式引用参与定位。归属、可用状态、附件和封面仍由 Refs 在写入事务中验证。坏 JSON、非法节点及跨社区图片均保留旧关系。                 |
| 评论创建、更新、重审 | 完整正文一次投影文本、版本、哈希及资产候选。结构验证通过后扫描原始 JSON 中的 `/a/asset_…/original`，按首次出现顺序去重。正文和代码路径均计入，只有显式 ID 的节点不计入。只匹配策略范围内的 active 图片。 |
| 文章发布、绑定审核   | 使用当前 Snapshot 的纯文本和图片使用关系，保留失效图片的历史身份。                                                                                                                                       |
| Doc 发布、重审       | 同样按 Snapshot 取证，限定 active 图片。两种文章路径都只取 inline、cover、cover_dark。                                                                                                                   |
| 签名                 | 按资产 ID 复核状态、版本、存储、类型和大小。失效图片或版本不符使整批失败。                                                                                                                               |

夹具的结构候选位置为 1、3、4、5、6、7。单社区审核依次命中文本、图片、代码中的三张图。扩大范围后追加另一社区图片。空数组合法，缺少完整选列标记、坏 JSON 和非法节点在提交审核前返回错误。

评论首发冻结版本、哈希、图片及策略范围。异步消费按版本和哈希匹配，仅查 plain_text。重审在完整读取后标记 `:full`。创建、更新及重放依赖 #694 的插入返回和强制预加载标记。局部读取由 06 维护，提及提取由 F2 维护。

## #694 合并基线复验

使用 c5d118da7 和独立测试库，补齐两项迁移。原生测试覆盖创建、回复、编辑、重放、部分选列拒绝、审核冻结与重审、MG1 投影和资产回滚。未发出外部请求。

```bash
unset PRESS_INTERNAL_URL
export MIX_ENV=test
mix test test/groupher_server/cms/{artiment_review,review_regression,front_desk_project,mentions_comment_write,mentions_mg1_projection}_test.exs test/groupher_server/cms/comments/review_blocks_test.exs test/groupher_server/cms/assets/{front_desk_review_evidence,usage_history_scope}_test.exs test/groupher_server/review_bot/media_test.exs --seed 621213 --max-cases 1
mix test test/groupher_server/cms/assets_test.exs:553 test/groupher_server/cms/assets_test.exs:915 test/groupher_server/cms/assets_test.exs:1642 test/groupher_server/cms/assets_test.exs:1674 test/groupher_server/cms/articles/public_body_test.exs:36 test/groupher_server/cms/articles/public_body_test.exs:163 --seed 621213 --max-cases 1
```

第一组 57 项通过，11.3 秒。第二组 6 项通过，4.3 秒，55 项按行号排除。编译第二组时，未改动的 assets_test.exs:1190 对 replace_use/4 报类型告警，该用例在排除范围内。

F0 的 756 字节正文发布共 156 条 SQL，66.124 毫秒。详情读取 13 条，审核读取 1 条，Press 投影零查询。单次 Repo 遥测另在临时测试副本中包围取证和重审调用，13 项通过，4.0 秒，seed 208062。耗时仅用于核对路径。

| 入口                | SQL 或事件数 |  调用耗时 | Repo 累计 |
| ------------------- | -----------: | --------: | --------: |
| 评论三图取证        |            1 |  270 微秒 |  180 微秒 |
| Snapshot 仅有效图片 |            1 |  407 微秒 |  368 微秒 |
| Snapshot 全部图片   |            1 |  317 微秒 |  299 微秒 |
| Doc 评论首次重审    |           33 | 9805 微秒 | 4197 微秒 |

评论按社区、public_ref、图片类型和 active 筛选。两条 Snapshot 查询均以 snapshot_id 绑定范围，按 position、id 排序。有效图片查询额外要求 active。重审夹具无图片，包含一次 comment_bodies 读取和六次无表名事件。

## #700 交叉预检

d0de881ff 与 #694 的共同祖先为 2c33eb7fe。#700 在文章和 Doc 发布前校验活动绑定实例，F4 在 register_review 读取已选正文。Press 双绑定夹具使用公开的 CMS.Articles.mirror/6，适应内部 mirror/3 的变化。后续联验应在两批合入后的独立测试库复跑上述命令，补跑 Press、articles/binding_instances_test.exs、articles/bindings_test.exs 和 mentions_mg1_storage_test.exs。核对失效绑定拒绝发布、同一快照的审核图片、评论重放标记和事务回滚。此次仅做三方合并预检。
