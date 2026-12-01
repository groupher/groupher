# Resolver 调用的 Context 接口命名盘点

> 本文记录该阶段的设计与验收范围。当前入口见[模块说明](../README.md)。

> 状态：根接口命名迁移已完成；四项 P2 整改已按 2026-11-29 定稿基线实施，测试落点与断言已同步。

2026-11-28 对当前源码逐文件读取 Elixir AST，并与编译后的函数和宏导出核对。34 个 resolver 文件涉及 9 个根模块、368 个不同调用签名。清理前 schema 另外使用 28 个根接口签名，包含字段投影与编译期宏。下方按文件列出现行名称和调用元数，方便直接查找。清单覆盖显式调用、管道和函数捕获。内部模块与 batch 回调在相应文件下单列。

## 命名约定

开发环境的使用示例见[本地 seed 工具箱](../local-seed-toolkit.md)。

现行[后端 Context 约定](../backend-context-convention-over-configuration.md)要求 Web 等外部调用方使用 Context 根 facade。[多入口架构](../cms-multi-entry-boundary.md)规定不同适配器共用同一个领域用例。seed、API 和 MCP 也应遵守根边界。根 FrontDesk 用来解析稳定引用。分页、错误匹配和协议转换各自保有独立职责。

业务用例采用动词开头、对象反映实际基数的名称。分页、请求状态、资源范围和其他会改变语义的限定词必须保留。同名候选要在整个 Context（含已有重载、默认参数）查冲突。命名可读性和调用权限分别审查，根函数的存在本身不构成对外授权。

## 已实施的接口清理

### 命令入口与参数

调用方为一次写操作生成命令 ID，同一次操作重试时复用原值。GraphQL 参数为 `commandId`，Elixir resolver、Context 根接口、内部模块和 Command 的参数统一写作 `command_id`。本地 seed 直接调用 CMS 时承担同样的调用方职责。保留的两条调用链如下（内部模块名相对于 CMS）。

| 用例         | 上游                                                                                               | CMS 根接口                                            | 内部接口                                                  | 执行命令                                                                    |
| ------------ | -------------------------------------------------------------------------------------------------- | ----------------------------------------------------- | --------------------------------------------------------- | --------------------------------------------------------------------------- |
| 创建社区     | GraphQL `createCommunity` 传入属性和命令 ID，resolver 提供当前用户；本地 seed 提供 owner 和命令 ID | `CMS.create_community(attrs, actor, command_id)`      | `Communities.create(attrs, actor, command_id)`            | `Communities.Commands.Create.execute(attrs, actor, command_id)`             |
| 给文章打标签 | 社区标签 resolver 提供文章、标签 ID、当前用户和请求中的命令 ID                                     | `CMS.tag_article(article, tag_id, actor, command_id)` | `Communities.set_tag(article, tag_id, actor, command_id)` | `Communities.Tags.Commands.Set.execute(article, tag_id, actor, command_id)` |

### 已删除的旧拒绝分支

根模块与内部实现已一起清理。创建社区删除 `CMS.create_community/2` 和 `Communities.create/2`。给文章打标签删除 `CMS.tag_article/2,3` 和 `Communities.set_tag/2,3`：两参数形式固定报缺少命令 ID，三参数形式即使有命令 ID 也固定报缺少操作者。若还有调用这些形式的代码，迁移调用方并显式传参，不保留兼容别名。

下表按**内部实现**记录已清理的旧分支和保留的有效子句。正常入口收到无效 ID 时的 Receipt 校验属于有效命令合同，应保留。

| 内部模块                   | 已清理的函数或分支                                                                                                                                                                                                                                                                                             |
| -------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Communities · 社区         | `create/2`、`update/3`、`retry_setup/3`、`subscribe/2`、`unsubscribe/2`（后两者通过私有 helper 固定拒绝）                                                                                                                                                                                                      |
| Communities · 分类         | `create_category/2`、`update_category/2`、`delete_category/2`、`set_category/2`、`unset_category/2`                                                                                                                                                                                                            |
| Communities · 标签         | `create_tag/4`、`update_tag/2,3`、`delete_tag/1,2`、`set_tag/2,3`、`unset_tag/2,3`                                                                                                                                                                                                                             |
| Communities · 标签组与排序 | `create_tag_group/3,4`、`update_tag_group/4,5`、`delete_tag_group/3,4`、`reindex_tags/3,4`、`reindex_tags_in_group/5`、`reindex_tags_across_groups/4`、`reindex_tag_groups/3,4`                                                                                                                                |
| CommunityApplications      | `cancel/3`、`start_review/3`、`approve/4`、`reject/4`、`retry_creation/3`                                                                                                                                                                                                                                      |
| Comments · 创建和回复      | `create_comment/4`、五参中以 Community 开头且缺命令 ID 的分支、`create_comment_payload/4`、`create_comment_result/4`、`reply_comment/3`、`reply_comment_payload/3`、`reply_comment_result/3`。保留 `create_comment(thread, article, body, actor, command_id)`                                                  |
| Comments · 删除和状态      | `delete_comment/2`、`delete_comment_result/2`、`accept_solution/2`、`revoke_solution/2`、`pin_comment/2`、`undo_pin_comment/2`。另有缺少操作者且固定返回登录错误的 `delete_comment/1`、`pin_comment/1`、`undo_pin_comment/1`                                                                                   |
| Comments 下层              | `Solution.accept/2`、`Solution.revoke/2`、`Commands.Create.create/4`、`Commands.Update.execute/3`、`Commands.Delete.execute/2`；`Commands.StateChange.execute/3` 仅删除 pin、undo_pin 分支，保留 fold、unfold                                                                                                  |
| Dashboard                  | `update/2`；`update/3` 中 section map + actor、section key + args 的缺 ID 分支；`update(community, key, args, actor)`；`save_custom_theme_preset/2,3`、`select_theme_preset/2,3`。保留 `update(community, %{dsb_section: key} = args, actor, command_id)` 和 `update(community, key, args, actor, command_id)` |
| Assets、Press              | `Assets.register_to_community/3`、`Assets.register/3`、`Assets.delete/2`、`Assets.archive/2`、`Assets.restore/2`、`Press.update_config/3`；有效入口使用四参数形式，根入口 `CMS.register_community_asset/3` 和旧别名 `Assets.register/4` 也已删除                                                               |

### GraphQL marker 字段读取

`doc_public_tree_node.marker`、`doc_cover_card_item.marker` 和 `community_tag.marker` 共用 GraphQL 的 `:marker` 类型。字段读取由[类型的私有 resolver](../../../backend/api/lib/groupher_server_web/schema/cms/spec.ex)处理，主题外观的嵌套字段复用同一读取逻辑。已删除 `CMS.get_marker_field/2` 根委托。CMS.Marker 保留写入时的图标、emoji 和颜色校验，以及写入规范化需要的内部 helper。

读取支持 atom 和字符串键，缺失字段或空输入返回 `nil`。`:type` 将 `:icon`、`"icon"`、`"ICON"` 统一读为 `:icon`，emoji 同理，无法识别的值返回 `nil`。

## 早期接口名称对照

前期迁移的 80 个函数名对照如下。完整的现行调用清单见下文。

| 所属根模块与旧函数                                     | 现名（同一模块）                            |
| ------------------------------------------------------ | ------------------------------------------- |
| **社区、分类和标签**                                   |                                             |
| `CMS.communities_create/3`                             | `create_community`                          |
| `CMS.communities_update/4`                             | `update_community`                          |
| `CMS.communities_request_destroy/3`                    | `request_community_destruction`             |
| `CMS.communities_fetch/2, /3`                          | `fetch_community`                           |
| `CMS.communities_paged/3`                              | `page_communities`                          |
| `CMS.communities_categories/0`                         | `list_community_categories`                 |
| `CMS.communities_check_name/1`                         | `check_community_slug_availability`         |
| `CMS.communities_create_category/3`                    | `create_community_category`                 |
| `CMS.communities_update_category/4`                    | `update_community_category`                 |
| `CMS.communities_delete_category/4`                    | `delete_community_category`                 |
| `CMS.communities_set_category/4`                       | `assign_community_category`                 |
| `CMS.communities_unset_category/4`                     | `unassign_community_category`               |
| `CMS.communities_create_tag/5`                         | `create_community_tag`                      |
| `CMS.communities_update_tag/4`                         | `update_community_tag`                      |
| `CMS.communities_delete_tag/3`                         | `delete_community_tag`                      |
| `CMS.communities_set_tag/4`                            | `tag_article`                               |
| `CMS.communities_unset_tag/4`                          | `untag_article`                             |
| `CMS.communities_create_tag_group/5`                   | `create_community_tag_group`                |
| `CMS.communities_update_tag_group/6`                   | `update_community_tag_group`                |
| `CMS.communities_delete_tag_group/5`                   | `delete_community_tag_group`                |
| `CMS.communities_tag_groups/1`                         | `list_community_tag_groups`                 |
| `CMS.communities_tag_stats/1, /3`                      | `get_community_tag_stats`                   |
| `CMS.communities_reindex_tag_groups/5`                 | `reindex_community_tag_groups`              |
| `CMS.communities_reindex_tags_in_group/6`              | `reindex_tags_in_group`                     |
| `CMS.communities_reindex_tags_across_groups/5`         | `reindex_tags_across_groups`                |
| `CMS.communities_subscribe/3`                          | `subscribe_to_community`                    |
| `CMS.communities_unsubscribe/3`                        | `unsubscribe_from_community`                |
| **社区管理员**                                         |                                             |
| `CMS.communities_admins_candidates/3`                  | `search_community_admin_candidates`         |
| `CMS.communities_admins_page/3`                        | `page_community_admins`                     |
| `CMS.communities_admins_members/4`                     | `page_community_admin_memberships`          |
| `CMS.communities_admins_requests/3`                    | `page_community_admin_requests`             |
| `CMS.communities_admins_create/6`                      | `create_community_admin_request`            |
| `CMS.communities_admins_decide/6`                      | `decide_community_admin_request`            |
| `CMS.communities_admins_cancel/4`                      | `cancel_community_admin_request`            |
| `CMS.communities_admins_update_permissions/6`          | `update_community_admin_permissions`        |
| `CMS.communities_admins_remove/5`                      | `remove_community_admin`                    |
| `CMS.communities_admins_leave/4`                       | `leave_community_admin_role`                |
| `CMS.communities_admins_current/2`                     | `get_current_community_admin_membership`    |
| `CMS.communities_admins_management_allowed/2`          | `check_community_admin_management_access`   |
| **文章协作者**                                         |                                             |
| `CMS.articles_co_authors_candidates/3`                 | `search_article_co_author_candidates`       |
| `CMS.articles_co_authors_members/3`                    | `page_article_co_authors`                   |
| `CMS.articles_co_authors_requests/3`                   | `page_article_co_author_requests`           |
| `CMS.articles_co_authors_permissions/2`                | `get_current_article_co_author_permissions` |
| `CMS.articles_co_authors_create_request/6`             | `create_article_co_author_request`          |
| `CMS.articles_co_authors_decide_request/6`             | `decide_article_co_author_request`          |
| `CMS.articles_co_authors_cancel_request/4`             | `cancel_article_co_author_request`          |
| `CMS.articles_co_authors_update_permissions/6`         | `update_article_co_author_permissions`      |
| `CMS.articles_co_authors_remove_member/5`              | `remove_article_co_author`                  |
| `CMS.articles_co_authors_leave_member/4`               | `leave_article_co_author_role`              |
| `CMS.articles_co_authors_reject_working_copy_access/2` | `reject_co_author_working_copy_access`      |
| **文章、主题、资产**                                   |                                             |
| `CMS.articles_create_article/5`                        | `create_article`                            |
| `CMS.articles_create_and_publish_article/5`            | `create_and_publish_article`                |
| `CMS.articles_publish_article/7`                       | `publish_article`                           |
| `CMS.articles_save_working_copy/8`                     | `save_article_working_copy`                 |
| `CMS.articles_delete_working_copy/5`                   | `delete_article_working_copy`               |
| `CMS.articles_fork_snapshot/7`                         | `fork_article_snapshot`                     |
| `CMS.dashboard_save_custom_theme_preset/4`             | `save_custom_theme_preset`                  |
| `CMS.dashboard_select_theme_preset/4`                  | `select_theme_preset`                       |
| `CMS.assets_page/3`                                    | `page_community_assets`                     |
| `CMS.assets_refs/4`                                    | `page_asset_references`                     |
| `CMS.assets_register_to_community/4`                   | `register_community_asset`                  |
| `CMS.assets_create_upload_intent/3`                    | `create_community_asset_upload_intent`      |
| `CMS.assets_complete_upload/1`                         | `complete_asset_upload`                     |
| `CMS.assets_delete/4`                                  | `delete_community_asset`                    |
| `CMS.wallpaper_prepare_upload/3`                       | `prepare_wallpaper_upload`                  |
| `CMS.wallpaper_publish/3`                              | `publish_wallpaper`                         |
| `CMS.wallpaper_restore_snapshot/3`                     | `restore_wallpaper_snapshot`                |
| **账号、会话、关注和收藏**                             |                                             |
| `Accounts.profiles_paged_users/3`                      | `page_users`                                |
| `Accounts.profiles_update_profile/2`                   | `update_profile`                            |
| `Accounts.profiles_revoke_browser_session/1`           | `revoke_browser_session`                    |
| `Accounts.profiles_unlink_oauth_identity/2`            | `unlink_oauth_identity`                     |
| `Accounts.profiles_complete_oauth_registration/3`      | `complete_oauth_registration`               |
| `Accounts.fans_follow/2`                               | `follow_user`                               |
| `Accounts.fans_undo_follow/2`                          | `unfollow_user`                             |
| `Accounts.fans_paged_followers/4`                      | `page_followers`                            |
| `Accounts.fans_paged_followings/4`                     | `page_followed_users`                       |
| `Accounts.collect_folders_create/2`                    | `create_collect_folder`                     |
| `Accounts.collect_folders_update/2`                    | `update_collect_folder`                     |
| `Accounts.collect_folders_delete/1`                    | `delete_collect_folder`                     |
| `Accounts.upvotes_paged_articles/3`                    | `page_upvoted_articles`                     |

**命名依据。** 创建管理员或协作者请求均可表示邀请或申请；决定请求可接受或拒绝，所以公开名保留 `request` 和 `decide`。授予成员资格、移除指定成员、当前成员主动退出是三个不同动作。社区销毁请求可能进入待处理状态，因此候选名保留 `request`。

查询名称区分读取单项、列表与分页。例如 `get_docs_publish_queue` 读取队列，`release_docs_queue` 才执行发布。Ticket 查询显式区分 public 和 internal。回收站操作用 `with_receipt` 表明返回回执。Root FrontDesk 的 `resolve_article` 等函数按稳定引用加载资源。

ErrorCat 的领域错误与 Auth 的错误码保留对应合同的名称。Elixir 布尔谓词保留问号，例如 `wallpaper_batch_published?`。这些接口的返回值是错误或判断结果。GraphQL 字段、持久化命令类型及 Receipt 身份继续使用各自的名称。

## 已完成：业务重构与评论查询优化

以下判断来自静态调用链和现有测试用例的审阅。本次评估未进行运行时授权探测、模糊测试或耗时测量。单条评论加载已预加载 `[:author, :body]`；`commentReconcileStates` 的正文由共享批量加载读取。测试已逐条核对正文、json 和分页基线。编辑打开和深链加载的实际耗时影响尚未测量。下列验收已在 `comment_body_sql_test.exs` 落地。

### 评论：用单条请求验证 SQL 次数

前端 [OneComment](../../../frontend/core/unit/Comments/schema.ts) 使用 [CommentFields](../../../frontend/core/unit/Comments/fragments.ts) 同时读取正文和版本。[单条加载](../../../backend/api/lib/groupher_server/cms/front_desk/comment.ex) 已预加载 `[:author, :body]`，两个[字段 resolver](../../../backend/api/lib/groupher_server_web/schema/helper/fields.ex) 对已加载正文直接取值，不会各查一次。字段区分已加载正文、已加载但缺失（nil）和未加载（`%Ecto.Association.NotLoaded{}`，也可用 `Ecto.assoc_loaded?/1` 判别）：前者直接取值，nil 返回既有错误；未加载时通过共享批量加载读取，两个字段共用结果。批量加载缺行时将 nil 映射为 `"comment body not found"`。

```graphql
query OneComment($comment: CommentPathInput!) {
  oneComment(comment: $comment) {
    body {
      html
      json
    }
    bodyVersion
  }
}
```

- 准备有正文的评论，执行上述请求。断言 html、json 和版本值均与 fixture 一致，且整个请求读取 CommentBody 的 SQL 恰好 **1 条**。参考[分页测试的 telemetry 计数](../../../backend/api/test/groupher_server/cms/comments/pagination_test.exs)，监听 Repo 的 `telemetry_prefix ++ [:query]`，只计请求期间读取正文表的 SQL，排除 fixture 写入。
- `commentReconcileStates` 对 N 条不同评论（N 至少为 2）同时请求 `body { html json }` 和 `bodyVersion`，逐条断言 `innerId` 到 `(html, json, version)` 的完整映射；整个请求读取 CommentBody 的 SQL 为 **1 条**。reconcile 查询不预加载 body，由共享批量加载读取，因此该用例同时覆盖未加载 association；缺行时 loader 返回 nil，字段 resolver 映射为 `"comment body not found"`。若实施时改为预加载，需另加字段级单测（`%Comment{body: %Ecto.Association.NotLoaded{}}`）覆盖未加载分支。
- 缺正文分两次请求：只选 `body` 和只选 `bodyVersion`，分别断言 GraphQL 字段错误的 message 为字符串 `"comment body not found"`，并按实际返回断言各自的字段路径。两个字段的路径不同，不能与 `oneComment` 或 reconcile 共用断言 helper。`body` 为非空字段，GraphQL 非空传播可能使该条或列表为 null，按实际返回断言。reconcile 另补一条：混入一条已删除正文的评论，断言共享 loader 缺行时返回同一 message，path 指向对应 entry 的 `comment.body`。
- 分页作为回归用例：同一个 fixture 发两次请求，一次选择 `body { html json }` 和 `bodyVersion`，一次不选择正文相关字段；先断言两次都返回预期 entries（id、内容、回复预览结构），再断言两次读取 CommentBody 的 SQL 次数相同，且等于该 fixture 的回归常量。基础 fixture（有正文的普通评论、无置顶、`mode: :timeline`）、置顶 fixture、回复预览 fixture（`mode: :replies`，不依赖 GraphQL 是否选择 `replies`）分别记录常量，注释写明测量 commit。当前常量为 1、2、3，测量于 2026-11-29，基线 commit `4b3b92dd7`。基线是回归常量，不在测试运行时比较两个版本。[分页查询](../../../backend/api/lib/groupher_server/cms/comments/query.ex) · [分页投影](../../../backend/api/lib/groupher_server/cms/comments/page_projection.ex)
- 可选：`mentionedComment` 与 `oneComment` 共用单条加载路径，补一条相同断言的回归，防止预加载只加到一个入口。

### 社区回收站：保持现有读写行为

将社区解析、权限、thread 检查和命令调用收进 CMS 用例。当前已知消费方是 GraphQL；本阶段验收覆盖现有 GraphQL 行为及直接调用 CMS 时的相同约束。未来入口复用是设计收益。

本批统一根入口命名：`CMS.page_community_trash/4`、`CMS.get_community_trash/4`、`CMS.page_community_trash_doc_members/5`、`CMS.hide_community_trash/5`、`CMS.restore_community_trash/7`。五个入口中只有 `page_community_trash_doc_members/5` 接收已解析的 `%Community{}`；其余四个接收有效的 `community_ref`，由 CMS 解析 public→admin。

- hide/restore 保留 public 后 admin 的社区解析顺序。对支持的 thread，无操作权限或文章 thread 不匹配均返回 `resource_not_found`；不支持的写入 thread 返回 `unsupported_community_trash_thread`。验证 restore 传递原记录 revision，同一 command ID 重试只产生一次写入。
- 读取行为按现有可观察结果冻结。表内请求均指向有效社区；`doc_members` 接收已解析的 `%Community{}`，其余四个入口接收有效的 `community_ref`，由 CMS 解析：

| 入口                                               | 无权限               | A 有权限 + 请求 B 的记录              |
| -------------------------------------------------- | -------------------- | ------------------------------------- |
| `get_community_trash`（普通文章）                  | `binding_not_found`  | `binding_not_found`                   |
| `page_community_trash`（普通文章）                 | `permission_denied`  | —                                     |
| `get_community_trash`（Doc 分支）                  | `resource_not_found` | `resource_not_found`                  |
| `page_community_trash_doc_members`                 | `permission_denied`  | `resource_not_found`                  |
| `hide_community_trash` / `restore_community_trash` | `resource_not_found` | `binding_not_found`（前置条件满足时） |

> 脚注 1：只有 `page_community_trash_doc_members/5` 接收已解析的 `%Community{}`，其余四个根入口接收有效的 `community_ref`，由 CMS 解析。
> 脚注 2：在「A 有权限 + 请求 B 的记录」场景中，`resource_not_found` 表示记录不属于请求社区。Doc 详情在无权限时也返回同一个错误，不能据此反推授权结果。

- 直接向 `CMS.page_community_trash_doc_members/5` 传入 A 社区和 B 的记录 ID，断言 `resource_not_found`；GraphQL 是嵌套字段，无法构造“A 社区 + B 记录”的组合。补测同社区 Doc 成员分页，显式 revision 优先于父记录 revision。[普通文章读路径](../../../backend/api/lib/groupher_server/cms/articles/community_trash_query.ex) · [Doc 读路径](../../../backend/api/lib/groupher_server/cms/doc_tree/community_trash_query.ex) · [resolver](../../../backend/api/lib/groupher_server_web/resolvers/cms/community_trash.ex)
- hide/restore 用 B 社区同 thread 的 article_id 时，需同时满足：actor 在请求社区有对应权限、thread 匹配、B 文章 state 为 `draft` 或 `published`（hide）、restore 的 revision 为 `"1"`、请求社区没有该文章的 binding；此时按 `article_id + community_id` 查 binding 失败，返回 `binding_not_found`。这是重构时容易丢失的第三条可观察行为。[binding 读取](../../../backend/api/lib/groupher_server/cms/articles/binding_trash_persist.ex)
- `binding_not_found` 只覆盖“请求社区没有该文章的 binding”。Gate 在加载本地 binding 时用 `%{missing: :article_binding}` 标记这一类失败；社区或文章 lifecycle 行缺失仍返回 `lifecycle_not_found`，用例不得把两者合并转换。回归用例在本地 binding 存在、删除文章 lifecycle 后断言 `lifecycle_not_found`。[Gate binding 加载](../../../backend/api/lib/groupher_server/cms/gate/access/load/query.ex)

### Import：身份、社区范围与重试

身份方案选用 adapter 验证凭据，resolver 调用 CMS 根接口把已验证的 claims 转成 typed principal，CMS 显式接收 principal，不从进程或 `context.cur_user` 补身份。

- `CMS.build_import_service_principal/1` 接受 adapter 已验证的 claims map，只校验形状：`audience`、`subject`、`token_id` 为非空 binary，`scopes` 为 `MapSet`。形状不符返回 `import_service_principal_invalid`；该函数不判断 audience/scope 是否匹配 Import 合同。
- `stage_doc_import_bodies/4`、`apply_doc_import/3`、`fail_doc_import/5`、`cancel_doc_import/3` 只接受 `%ServicePrincipal{}`，先 `authorize_import/1` 精确校验 audience 为 `phoenix:import-api` 且包含 `import:write`。直接传入 claims map 或其他形状不做隐式转换，返回 `import_service_principal_invalid`。
- CMS 将 principal 视为可信调用方传入的内部合同，并校验类型、audience 和 scope；Elixir struct 可由进程内代码构造，因此该合同不能阻止恶意进程内调用者伪造 principal，凭据验签与过期校验由 adapter/Auth 负责。[GraphQL 权限配置](../../../backend/api/lib/groupher_server_web/schema/cms/import.ex)
- `startDocImport` 保留 login 与 DelegatedScope。以同一 `community_id + preview_ref` 重提：同一有权限 actor、完整 intent 一致时返回同一个 Job；换成另一名同样有权限的 actor 时返回 `import_intent_conflict`。Gate 先于 job 查找，第二位 actor 必须具备权限才能验证冲突分支。[创建与重试](../../../backend/api/lib/groupher_server/cms/import/jobs.ex)
- `importJob` 按登录用户的社区导入权限读取。已获 A 社区权限的用户用 B 的 job_ref 查询 A 时返回 `import_job_not_found`。
- 服务操作在 middleware 层：没有服务身份（仅普通用户登录态）返回 `invalid_service_token`；服务 principal 缺所需 scope 返回 `service_scope_forbidden`。测试使用两个专用 profile：`import`（正确 audience + `import:write`）和 `import-no-scope`（正确 audience、无 scope），保留现有 `enabled` 测试身份不动。根入口另断言 `%User{}`、错误 audience、错误 scope 均返回 `import_service_principal_invalid`。[ServiceScope](../../../backend/api/lib/groupher_server_web/middleware/service_scope.ex)
- 成功路径：HTTP 用 `import` profile 执行 `stageDocImportBodies`，断言返回的 Job 状态，并在 apply 前按当前 Job 与 `external_ref` 断言 `import_job_items.content_status` 为 `ready`、`import_job_bodies` 存在且正文内容匹配；apply 后再断言完成结果与 Job 持久化状态。根入口另补 apply/fail/cancel 成功路径，分别断言完成结果、`failed` 与 code/message、`cancelled` 与正文清理。HTTP 覆盖 stage 和 apply 的接线，三条根入口成功用例独立验收。
- `previewDocImportTarget` 同为 ServiceScope-only，已经调用 CMS 入口，不在本批迁移范围。

### ReviewBot：社区配置读取与写入口冻结

当前 `configs_for_target/2` 先读平台配置，再读社区配置；即使社区配置存在，缺平台配置也会报错。社区配置读取入口 `ReviewBot.get_community_config/3` 授权后只读取社区配置，返回 `{:ok, config}` 或相应错误。`configs_for_target/2` 保留两层读取，继续服务 CMS 的评论、文章审核和重审流程。[配置读取](../../../backend/api/lib/groupher_server/review_bot/config.ex)

resolver 校验 GraphQL scope，通过 FrontDesk 把 slug 解析为 Community，再将 typed scope、显式 actor 和 subject_type 传给 ReviewBot。业务用例先授权，再按 community ID 和 subject_type 读取社区配置。[resolver](../../../backend/api/lib/groupher_server_web/resolvers/review_bot.ex) · [typed scope 授权](../../../backend/api/lib/groupher_server/review_bot/authorization.ex)

- 读入口：只在加载 Passport scope 的那一步把 `:invalid_scope` 转成 `permission_denied`；`passport_allowed?`、`allowed_community?` 返回的其他错误原样传出。空 actor + 有效社区 scope、无 `review.read`、直接传入 platform scope 均返回 `permission_denied`；GraphQL resolver 对 platform 或非法 scope 仍返回 `invalid_config`。
- 写入口：本批不改变现有合同，冻结两条现状——空 actor + 有效社区 scope、platform scope + 有效 actor，其余参数合法，均返回 `invalid_config`。测试名写明是冻结现状，不是审计验收；写入口是否对齐 `permission_denied` 另定合同。
- 有权限、只有社区配置时返回该社区配置；只有平台配置时（fixture 先删除社区创建时 seed 的默认配置）返回 `config_not_found`。两个场景都捕获 `review_bot_configs`：恰好 **1 条**社区查询、**0 条**平台查询（无 `IS NULL`），缺配置场景也计数。
- 测试落点：`community_config_test.exs` 扩为 DB 测试；成功读取和缺配置的 GraphQL 用例落在新建 `backend/api/test/groupher_server_web/query/cms/review_bot_config_test.exs`。

### 实施契约与测试落点

下表把四条验收落成可执行的入口、归属层和测试落点。入口名按 2026-11-29 定稿的执行；评论和 ReviewBot 的断言能区分实施前后，回收站与 Import 的行为保持用例只证明回归，只有改调新入口的用例才构成重构证据。

| 范围       | 目标入口与返回                                                                                                                                                                                                                                                       | 归属层与改动文件                                                                                                                                                         | 测试落点与断言                                                                                                                                                                                                                                                                                                                                                    |
| ---------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 评论       | 单条加载预加载 `[:author, :body]`；已加载正文直接读取，nil 返回既有缺正文错误；未加载时两个字段通过共享批量加载读取同一结果。                                                                                                                                        | CMS 读路径；`cms/front_desk/comment.ex` 保持 preload，`schema/helper/fields.ex` 不成为第二查询点。                                                                       | `comment_body_sql_test.exs`：单条请求选 html/json/version 且 1 条 SQL；reconcile N≥2 逐条核对 innerId 与 html/json/version 且 1 条 SQL；缺正文分 body、bodyVersion 两次请求断言 message 与各自 path；分页同一 fixture 两次请求先核对结果，再比较 SQL 次数与固定基线。                                                                                             |
| 回收站     | 已有 `CMS.Articles.CommunityTrash` 用例；根入口统一为 `page_community_trash`、`get_community_trash`、`page_community_trash_doc_members`、`hide_community_trash`、`restore_community_trash`。只有 doc_members 接收已解析的 `%Community{}`，其余接收 `community_ref`。 | 用例承担 public→admin、authorize、match_thread、命令与 receipt；resolver 只做参数适配并调 CMS 根；改动 `resolvers/cms/community_trash.ex`、`cms.ex`。                    | 扩 `community_trash_command_test.exs` 和 `community_doc_trash_query_test.exs` 直调新根入口；按行为矩阵冻结 get/page/doc get/doc members 的错误；补 A 社区 + B 记录的 doc_members 直接调用、跨社区 hide/restore 的 binding_not_found、同 command 重放只写一次；新建 GraphQL `community_trash_test.exs` 覆盖错误与显式 revision。                                   |
| Import     | 根上 `build_import_service_principal/1` 接收 claims map；`start_doc_import/3`、`get_doc_import_job/3` 接收用户；`stage_doc_import_bodies/4`、`apply_doc_import/3`、`fail_doc_import/5`、`cancel_doc_import/3` 只接收 `%ServicePrincipal{}` 并校验 audience/scope。   | 构造器只做 claims→struct 转换；服务入口只接受 struct；ServiceScope/DelegatedScope 在 middleware 验证凭据。改动 `cms.ex`、`cms/import/service_principal.ex`、`resolver`。 | 扩 `import_entry_test.exs`：构造器接受合法 claims map、拒绝形状错误；服务入口拒绝 `%User{}`、claims map、错误 audience/scope；有效 principal 走 stage、apply、fail、cancel 四条成功路径。新建 GraphQL `import_test.exs`：`import` profile 跑 stage 并断言状态与持久化；无服务身份、`import-no-scope`、根入口拒绝分层断言。`import_flow_test.exs` 保持内部工作流。 |
| ReviewBot  | `ReviewBot.get_community_config/3` 先授权再读社区行；`configs_for_target/2` 不动。写入口本批只冻结现状。                                                                                                                                                             | 授权处只转换加载 scope 的 `:invalid_scope`；resolver 传 typed scope、actor、subject_type。改动 `review_bot/authorization.ex`、`review_bot.ex`。                          | 读：空 actor、无 `review.read`、platform 直调均 `permission_denied`；GraphQL platform 锁定 `invalid_config`；社区-only 成功、平台-only `config_not_found`，两者都 1 条社区查询、0 条平台查询。写：空 actor/platform 各返回 `invalid_config`，测试名标冻结。落点：`community_config_test.exs`、`review_bot_config_test.exs` 与 `review_bot_contract_test.exs`。    |
| 夹具与断言 | —                                                                                                                                                                                                                                                                    | —                                                                                                                                                                        | 缺正文用 `Repo.delete` 删 `CommentBody`；`import`/`import-no-scope` profile 不带 `*`；构造器与服务操作分开断言 claims map 与 struct；写次数用 telemetry 或表行数；跨社区写用例使用 published B 文章、revision `"1"`、无本地 binding。                                                                                                                             |

本批交付 ReviewBot 读入口窄修复与三读两写测试、Import 两个 profile 与根入口矩阵、回收站五入口改名与行为矩阵、评论精确断言、审计文档同步。全局授权错误统一、Import 根入口输入合同、零调用委托清理、检查器扩围继续单列。

### 其他待办

| 待办                                   | 现状与改法                                                                                                                                                                                                                                                         | 验收重点                                                                                                                                                    |
| -------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | ----------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 标签、Dashboard、OpenGraph（代码组织） | 已完成：标签 batch 回调改接 `CMS.list_community_tag_group_titles/2`；主题与第三方分析字段通过 CMS 根入口读取；GraphQL 和 HTTP 的链接预览共用 `GroupherServer.LinkMetadata`。                                                                                       | 标签仍按批读取且多条合批 1 条 SQL；默认主题、自定义主题和分析配置的返回值一致；启用列表过滤掉已保存但格式非法的分析配置；两个预览入口各自保留现有响应格式。 |
| Resolver 检查（工具改进）              | 已完成：新增 `pnpm report:resolver-boundary` 报告命令；`check:resolver-boundary` 启用 `persistence_access`、`context_internal_call`、`callback_target`、`persistence_shape` 四条 strict 规则，扫描 resolvers、schema 与 context registry，并固定 baseline commit。 | 报告 83 文件 0 findings、0 项人工复核；仅变更 schema 文件也能触发 pre-commit；确认型违规阻断，既有合法 struct 匹配、ErrorCat pattern 和分页转换不被误报。   |

已实施的授权错误合同、Import 根接口输入、零调用委托清理、检查器扩围，以及标签、Dashboard 和 OpenGraph 迁移见 [Resolver 与 Context 后续修复](resolver-context-fix.md)。

## 当前调用清单

业务根模块的不同签名数：Accounts 45、Activity 6、AlertWall 12、Analysis 11、Auth 3、CMS 277、FrontDesk 7、Messaging 3、ReviewBot 4。计数来自 2026-11-28 扫描；2026-11-29 按当前代码校正了 community_trash、import_resolver、review_bot 三个文件的条目，计数未重算。文件按目录排序；同一文件内的重复调用只列一次。

### [accounts/mailbox.ex](../../../backend/api/lib/groupher_server_web/resolvers/accounts/mailbox.ex)

- `Accounts`　`get_mailbox_status/1`
- `Messaging`　`mark_all_messages_read/2`、`mark_messages_read/3`、`page_messages/4`
- `Pagi`　`from_input/1`

### [accounts/profile_view_tracker.ex](../../../backend/api/lib/groupher_server_web/resolvers/accounts/profile_view_tracker.ex)

- `Accounts`　`track_profile_view/4`

### [accounts/profiles.ex](../../../backend/api/lib/groupher_server_web/resolvers/accounts/profiles.ex)

- `Accounts`　`account_login_error/1`、`get_user/1`、`get_user/2`、`list_default_community_suggestions/0`、`page_administered_communities/2`、`page_published_articles/5`、`page_published_comments/5`、`page_subscribed_communities/3`、`page_users/3`、`search_users/1`、`update_profile/2`
- `Pagi`　`from_input/1`

### [accounts/relationships.ex](../../../backend/api/lib/groupher_server_web/resolvers/accounts/relationships.ex)

- `Accounts`　`add_article_to_collect_folder/4`、`create_collect_folder/2`、`delete_collect_folder/1`、`follow_user/2`、`page_collect_folder_articles/4`、`page_collect_folders/4`、`page_followed_users/4`、`page_followers/4`、`page_upvoted_articles/3`、`remove_article_from_collect_folder/4`、`unfollow_user/2`、`update_collect_folder/2`
- `Pagi`　`from_input/1`

### [accounts/sessions.ex](../../../backend/api/lib/groupher_server_web/resolvers/accounts/sessions.ex)

- `Accounts`　`account_blocked_error/1`、`cancel_oauth_link/3`、`claim_oauth_link/5`、`complete_oauth_registration/3`、`confirm_oauth_link/5`、`current_session_error/1`、`get_oauth_link_summary/3`、`get_oauth_registration_summary/1`、`get_session_state/1`、`invalid_browser_access_claims_error/1`、`list_linked_oauth_accounts/1`、`list_oauth_providers/0`、`record_verified_oauth_identity/4`、`revoke_browser_session/1`、`session_expired_error/1`、`session_revoked_error/1`、`session_unavailable_error/1`、`sign_in_with_oauth/4`、`start_oauth_link/2`、`unlink_oauth_identity/2`
- `Accounts.Profiles.ErrorCat`　`error_pattern/1`
- `Auth`　`contract_service_token_invalid/0`、`contract_session_revoked/0`、`contract_token_invalid/0`
- `CMS`　`redeem_production_seed_login/2`
- `GroupherServerWeb.ErrorCat`　`invalid_service_token/1`、`service_auth/1`

### [alert_wall.ex](../../../backend/api/lib/groupher_server_web/resolvers/alert_wall.ex)

- `AlertWall`　`count_active_item_reports/1`、`count_active_reports_by_user/1`、`count_item_reports/1`、`get_item/2`、`invalid_report_error/0`、`item_not_found_error/0`、`list_items/4`、`page_item_reports/3`、`page_own_reports/3`、`resolve_item/5`、`submit_report/5`、`withdraw_report/3`
- `CMS`　`permission_denied_error/0`
- `FrontDesk`　`resolve_article/2`、`resolve_comment/2`、`resolve_community/2`、`resolve_community/3`、`resolve_user/2`

### [cms/activity.ex](../../../backend/api/lib/groupher_server_web/resolvers/cms/activity.ex)

- `Activity`　`export_community_logs/4`、`get_community_log_config/2`、`get_community_log_event/3`、`get_community_log_stats/4`、`list_article_logs/3`、`list_community_logs/5`
- `Pagi`　`from_input/1`

### [cms/analysis.ex](../../../backend/api/lib/groupher_server_web/resolvers/cms/analysis.ex)

- `Analysis`　`get_active_web_visitors_for_dashboard/1`、`get_article_insights_trend_by_public_filter/3`、`get_web_environment_trends/3`、`get_web_location_trends/3`、`get_web_page_trends/3`、`get_web_source_trends/3`、`get_web_summary/2`、`get_web_tracking_website_id/1`、`get_web_traffic_trends/2`、`get_web_trends_overview/2`、`get_web_visitor_location_map/1`

### [cms/article_co_authors.ex](../../../backend/api/lib/groupher_server_web/resolvers/cms/article_co_authors.ex)

- `CMS`　`cancel_article_co_author_request/4`、`create_article_co_author_request/6`、`decide_article_co_author_request/6`、`get_current_article_co_author_permissions/2`、`leave_article_co_author_role/4`、`page_article_co_author_requests/3`、`page_article_co_authors/3`、`remove_article_co_author/5`、`search_article_co_author_candidates/3`、`update_article_co_author_permissions/6`

### [cms/article_stats.ex](../../../backend/api/lib/groupher_server_web/resolvers/cms/article_stats.ex)

- `CMS`　`get_public_article_stats/3`

### [cms/articles.ex](../../../backend/api/lib/groupher_server_web/resolvers/cms/articles.ex)

- `CMS`　`article_public_head_conflict/0`、`check_article_working_copy_access/4`、`create_and_publish_article/5`、`create_article/5`、`delete_article_working_copy/5`、`diff_article_versions/4`、`fork_article_snapshot/7`、`get_article_cover_edit_info/2`、`get_article_history_event/4`、`get_trashed_article/4`、`list_article_snapshots/2`、`list_article_working_copies/2`、`mirror_article/6`、`move_article/6`、`page_article_history_events/3`、`page_articles/4`、`page_trashed_articles/4`、`parse_article_path/2`、`permanently_delete_trash_action_in_scope/5`、`permanently_delete_trashed_article_with_receipt/3`、`pin_article/4`、`publish_article/7`、`reject_co_author_working_copy_access/2`、`resolve_article_ref/2`、`resolve_article_snapshot_ref/4`、`resource_not_found_error/0`、`restore_trashed_article_with_receipt/3`、`save_article_working_copy/8`、`set_article_category/4`、`sink_article/3`、`trash_article_with_receipt/3`、`unmirror_article/4`、`unpin_article/4`、`unsink_article/3`
- `FrontDesk`　`resolve_article/2`、`resolve_community/1`
- `GroupherServerWeb.ErrorCat`　`service_scope_forbidden/1`
- `GroupherServerWeb.Resolvers.CMS.HistoryOrigin`　`from_context/1`
- `Pagi`　`from_input/1`

### [cms/artiment_mentions.ex](../../../backend/api/lib/groupher_server_web/resolvers/cms/artiment_mentions.ex)

- `CMS`　`get_mention_graph_revision/2`、`page_incoming_mentions/3`、`page_mention_graph/4`、`page_mention_graph_article_comments/4`、`page_outgoing_mentions/3`
- `Pagi`　`from_input/2`

### [cms/artiment_status.ex](../../../backend/api/lib/groupher_server_web/resolvers/cms/artiment_status.ex)

- `CMS`　`get_artiment_status/2`

### [cms/assets.ex](../../../backend/api/lib/groupher_server_web/resolvers/cms/assets.ex)

- `CMS`　`complete_asset_upload/1`、`create_community_asset_upload_intent/3`、`delete_community_asset/4`、`get_asset_origin_info/1`、`get_community_asset_stats/2`、`get_community_asset_usage/1`、`page_asset_references/4`、`page_community_assets/3`、`register_community_asset/4`、`wallpaper_batch_published?/1`
- `CMS.Assets.ErrorCat`　`error_pattern/1`
- `Pagi`　`from_input/1`

### [cms/command_payload.ex](../../../backend/api/lib/groupher_server_web/resolvers/cms/command_payload.ex)

未发现静态限定的项目模块调用。

### [cms/comments.ex](../../../backend/api/lib/groupher_server_web/resolvers/cms/comments.ex)

- `CMS`　`accept_comment_solution/3`、`add_reaction/4`、`create_comment/5`、`delete_comment/4`、`get_article_comments_state/4`、`get_comment/1`、`get_comment/2`、`get_comment_viewer_states/3`、`get_mentioned_comment/3`、`lock_article_comments/3`、`page_comment_participants/4`、`page_comment_replies/5`、`page_comments/7`、`pin_comment/3`、`reconcile_comment_states/3`、`remove_reaction/4`、`remove_upvote/3`、`reply_to_comment/5`、`resolve_community_ref/1`、`revoke_comment_solution/3`、`unlock_article_comments/3`、`unpin_comment/3`、`update_comment/6`、`upvote/3`
- `Pagi`　`from_input/1`

### [cms/communities.ex](../../../backend/api/lib/groupher_server_web/resolvers/cms/communities.ex)

- `CMS`　`assign_community_category/4`、`check_community_slug_availability/1`、`create_community/3`、`create_community_category/3`、`create_community_tag/5`、`create_community_tag_group/5`、`delete_community_category/4`、`delete_community_tag/3`、`delete_community_tag_group/5`、`fetch_community/2`、`fetch_community/3`、`get_community_count_by_type/2`、`get_community_tag_stats/1`、`get_community_tag_stats/3`、`list_community_categories/0`、`list_community_tag_groups/1`、`page_communities/3`、`page_community_members/5`、`reindex_community_tag_groups/5`、`reindex_tags_across_groups/5`、`reindex_tags_in_group/6`、`request_community_destruction/3`、`resolve_community_ref/2`、`subscribe_to_community/3`、`tag_article/4`、`unassign_community_category/4`、`unsubscribe_from_community/3`、`untag_article/4`、`update_community/4`、`update_community_category/4`、`update_community_tag/4`、`update_community_tag_group/6`
- `CMS.Communities`　`tag_group_titles/2`
- `Pagi`　`from_input/1`

### [cms/community_admins.ex](../../../backend/api/lib/groupher_server_web/resolvers/cms/community_admins.ex)

- `CMS`　`cancel_community_admin_request/4`、`check_community_admin_management_access/2`、`create_community_admin_request/6`、`decide_community_admin_request/6`、`get_current_community_admin_membership/2`、`leave_community_admin_role/4`、`page_community_admin_memberships/4`、`page_community_admin_requests/3`、`page_community_admins/3`、`remove_community_admin/5`、`search_community_admin_candidates/3`、`update_community_admin_permissions/6`
- `Pagi`　`from_input/1`

### [cms/community_applications.ex](../../../backend/api/lib/groupher_server_web/resolvers/cms/community_applications.ex)

- `CMS`　`approve_community_application/5`、`cancel_community_application/4`、`complete_community_application_logo_upload/1`、`create_community_application_logo_upload_intent/2`、`get_application_community/1`、`get_community_application_applicant/1`、`get_community_application_event_actor/1`、`get_community_application_logo/1`、`get_community_application_logo_origin/1`、`get_community_application_review_detail/2`、`get_community_application_reviewer/1`、`get_community_application_state/1`、`get_own_community_application/2`、`page_community_application_events/2`、`page_community_application_review_queue_by_public_filter/3`、`reject_community_application/5`、`retry_community_application_creation/4`、`retry_community_application_setup/4`、`start_community_application_review/4`、`submit_community_application/3`
- `CMS.ErrorCat`　`error_pattern/1`
- `ErrorCat`　`code/1`、`custom/0`

### [cms/community_trash.ex](../../../backend/api/lib/groupher_server_web/resolvers/cms/community_trash.ex)

- `CMS`　`page_community_trash_doc_members/5`、`get_community_trash/4`、`hide_community_trash/5`、`page_community_trash/4`、`restore_community_trash/7`、`resource_not_found_error/0`
- `Pagi`　`from_input/1`

### [cms/dashboard.ex](../../../backend/api/lib/groupher_server_web/resolvers/cms/dashboard.ex)

- `CMS`　`save_custom_theme_preset/4`、`select_theme_preset/4`、`update_dashboard/4`、`update_dashboard/5`

### [cms/docs.ex](../../../backend/api/lib/groupher_server_web/resolvers/cms/docs.ex)

- `CMS`　`add_doc_cover_card/4`、`approve_docs_queue/4`、`begin_doc_edit/5`、`command_result_unavailable/0`、`configure_docs_queue/6`、`create_docs_workspace_node/5`、`delete_docs_workspace_node/7`、`dequeue_docs/6`、`docs_approval_not_allowed/0`、`docs_approval_required/0`、`docs_delete_diverged_tree/0`、`docs_discard_confirmation_required/0`、`docs_discard_confirmation_stale/0`、`docs_invalid_merge_choice/0`、`docs_publication_read_unavailable/0`、`docs_queue_copy_revision_conflict/0`、`docs_queue_version_conflict/0`、`docs_restore_node_conflict/0`、`docs_self_approval_forbidden/0`、`docs_state_conflict/0`、`docs_trash_in_use/0`、`duplicate_docs_workspace_node/5`、`enqueue_docs/5`、`fetch_community/2`、`get_doc_cover/3`、`get_doc_editor/3`、`get_doc_post_publish_conflict/3`、`get_docs_approval_diff/3`、`get_docs_publish_queue/2`、`get_docs_queue_member/3`、`get_docs_queue_policy/2`、`get_docs_release_detail/4`、`get_docs_workspace_tree/2`、`get_public_doc_tree/1`、`list_doc_publication_notices/2`、`list_doc_snapshot_history/4`、`list_docs_release_history/3`、`merge_docs_queue_copy/8`、`move_docs_workspace_node/7`、`pin_doc_to_cover/4`、`preview_docs_dequeue/4`、`preview_docs_queue/3`、`preview_docs_workspace_deletion/5`、`purge_docs_workspace_trash/5`、`release_docs_queue/4`、`remove_doc_cover_card/4`、`reorder_doc_cover_cards/4`、`reorder_pinned_cover_docs/4`、`resolve_doc_post_publish_conflict/8`、`restore_doc_snapshot/7`、`restore_docs_workspace_node/9`、`save_docs_queue_copy/7`、`unpin_doc_from_cover/4`、`update_doc_cover_card_appearance/5`、`update_docs_workspace_node/6`、`update_pinned_doc_appearance/5`

### [cms/history_origin.ex](../../../backend/api/lib/groupher_server_web/resolvers/cms/history_origin.ex)

未发现静态限定的项目模块调用。

### [cms/interactions.ex](../../../backend/api/lib/groupher_server_web/resolvers/cms/interactions.ex)

- `CMS`　`add_reaction/4`、`format_emotions/2`、`get_article_interaction_states_for_paths/2`、`page_article_collectors/2`、`page_upvoters/2`、`remove_reaction/4`、`remove_upvote/3`、`upvote/3`
- `Pagi`　`from_input/1`

### [cms/open_graph.ex](../../../backend/api/lib/groupher_server_web/resolvers/cms/open_graph.ex)

- `Helper.OgInfo`　`get/1`

### [cms/passport.ex](../../../backend/api/lib/groupher_server_web/resolvers/cms/passport.ex)

- `CMS`　`build_global_passport_scope/1`

### [cms/press.ex](../../../backend/api/lib/groupher_server_web/resolvers/cms/press.ex)

- `CMS`　`get_community_rss_feed/2`、`get_press_article/1`、`get_press_config/1`、`get_press_site_manifest/1`、`get_thread_rss_feed/3`、`parse_article_path/1`、`update_press_config/4`

### [cms/review.ex](../../../backend/api/lib/groupher_server_web/resolvers/cms/review.ex)

- `CMS`　`check_passport_authorization/3`、`decide_review_target/5`、`get_current_review_for_scope/1`、`get_review_notice_for_author/2`、`invalid_review_block_error/0`、`list_pending_artiment_reviews/3`、`list_review_decision_actions/0`、`list_review_history_for_scope/3`、`permission_denied_error/0`、`recheck_review_target/4`、`resolve_article_binding/2`
- `FrontDesk`　`resolve_article/2`、`resolve_comment/2`、`resolve_community/1`、`resolve_community/2`、`resolve_community/3`

### [cms/search.ex](../../../backend/api/lib/groupher_server_web/resolvers/cms/search.ex)

- `CMS`　`search_artiments/2`、`search_communities/1`、`search_communities/2`、`search_communities/3`

### [cms/tickets.ex](../../../backend/api/lib/groupher_server_web/resolvers/cms/tickets.ex)

- `CMS`　`add_ticket_case_member/6`、`add_ticket_case_worker/6`、`add_ticket_update/9`、`create_ticket_case/4`、`create_ticket_from_post/5`、`create_ticket_worker/6`、`ensure_ticket_draft/5`、`get_internal_ticket/3`、`get_post_ticket_progress/2`、`get_public_ticket/2`、`link_ticket_source/7`、`list_grouped_internal_tickets/4`、`list_grouped_public_tickets/2`、`list_internal_tickets_linked_to_post/3`、`move_ticket/7`、`move_ticket_to_draft/6`、`page_internal_ticket_activity/4`、`page_internal_tickets/4`、`page_public_tickets/3`、`publish_ticket/9`、`remove_ticket_case_member/6`、`save_ticket_draft/7`、`search_internal_tickets/5`、`set_ticket_assignees/6`、`set_ticket_facets/6`、`set_ticket_tags/6`、`transition_ticket/6`、`unlink_ticket_source/6`、`update_ticket/6`

### [cms/view_tracker.ex](../../../backend/api/lib/groupher_server_web/resolvers/cms/view_tracker.ex)

- `CMS`　`get_article_view_states_for_paths/2`、`track_article_view/4`
- `FrontDesk`　`resolve_article/1`

### [cms/wallpaper.ex](../../../backend/api/lib/groupher_server_web/resolvers/cms/wallpaper.ex)

- `CMS`　`prepare_wallpaper_upload/3`、`publish_wallpaper/3`、`restore_wallpaper_snapshot/3`

### [import_resolver.ex](../../../backend/api/lib/groupher_server_web/resolvers/import_resolver.ex)

- `CMS`　`apply_doc_import/3`、`build_import_service_principal/1`、`cancel_doc_import/3`、`check_resource_access/3`、`fail_doc_import/5`、`get_doc_import_job/3`、`preview_doc_import/3`、`stage_doc_import_bodies/4`、`start_doc_import/3`

### [review_bot.ex](../../../backend/api/lib/groupher_server_web/resolvers/review_bot.ex)

- `CMS`　`permission_denied_error/0`
- `FrontDesk`　`resolve_community/2`
- `ReviewBot`　`get_community_config/3`、`invalid_config_error/0`、`update_config/6`

## Schema 补充

以下包含 schema 定义阶段的枚举、类型辅助和字段投影，改名时先确认用途。

### [cms/cms_metrics.ex](../../../backend/api/lib/groupher_server_web/schema/cms/cms_metrics.ex)

- `CMS`　`expand_article_order_values/0`、`expand_article_sort_values/0`、`expand_artiment_category_values/0`、`expand_artiment_status_values/0`、`expand_artiment_thread_values/0`、`expand_comment_sort_values/0`、`expand_community_sort_values/0`

### [cms/cms_queries.ex](../../../backend/api/lib/groupher_server_web/schema/cms/cms_queries.ex)

- `CMS.Dashboard.ThemePreset`　`options/0`
- `CMS.Dashboard.ThirdPartyAnalytics`　`providers/0`

### [cms/dashboard/enums.ex](../../../backend/api/lib/groupher_server_web/schema/cms/dashboard/enums.ex)

- `CMS`　`expand_dashboard_kanban_board_values/0`

### [cms/review_mutations.ex](../../../backend/api/lib/groupher_server_web/schema/cms/review_mutations.ex)

- `CMS`　`expand_review_result_action_values/0`

### [cms/spec.ex](../../../backend/api/lib/groupher_server_web/schema/cms/spec.ex)

- `CMS`　`encode_snapshot_member_ref/1`、`get_article_body_document/1`、`get_snapshot_thread_fields/1`、`get_wallpaper/1`、`get_wallpaper_settings/1`、`get_working_copy_thread_fields/1`、`list_snapshot_tag_ids/1`、`list_wallpaper_history/2`、`list_working_copy_tag_ids/1`
- `CMS.Dashboard.ThemePreset`　`custom_base_preset/1`、`options/1`、`resolve/2`
- `CMS.Dashboard.ThirdPartyAnalytics`　`enabled_valid_configs/1`
- `Helper.ORM.Pagi.Page`　`info/1`

### [helper/fields.ex](../../../backend/api/lib/groupher_server_web/schema/helper/fields.ex)

- `CMS`　`get_dashboard_field_macro_schema/1`、`invalid_body_error/1`、`list_configured_artiment_emotions/0`、`list_configured_artiment_threads/0`、`list_configured_comment_emotions/0`、`list_dashboard_field_enum_values/1`、`list_dashboard_kanban_boards/0`、`list_dashboard_rainbow_colors/0`、`list_passport_actions/0`
- `Helper.ORM.Pagi.Page`　`info/1`
- `Repo`　`get_by/2`

### [helper/imports.ex](../../../backend/api/lib/groupher_server_web/schema/helper/imports.ex)

- `CMS`　`list_configured_artiment_threads/0`

### [helper/objects.ex](../../../backend/api/lib/groupher_server_web/schema/helper/objects.ex)

- `CMS`　`list_configured_artiment_threads/0`

### [helper/queries.ex](../../../backend/api/lib/groupher_server_web/schema/helper/queries.ex)

- `CMS`　`list_configured_artiment_threads/0`
