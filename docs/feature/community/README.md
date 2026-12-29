# Community Feature

> 状态：current

管理员邀请从 GraphQL 的 create 和 decide 操作进入 CMS，邀请须经对方接受才生效。修改成员准入时，连同待处理邀请列表、当前成员身份和移除后的授权一起检查。[管理操作与查询](../../../backend/api/lib/groupher_server_web/resolvers/cms/community_admins.ex) · [邀请流程测试](../../../backend/api/test/groupher_server_web/mutation/cms/community_admin_requests_test.exs) · [成员移除后的准入](../../../backend/api/test/groupher_server/cms/passport/community_admission_review_test.exs)

社区订阅关系的目标归属与自动订阅清理见 [Subs 规划](../subs/README.md)。

[普通成员连续性证明](../../migrations/evidence/community-membership-proof.md)仅用于隔离测试。管理员与订阅关系不能证明普通成员资格。当前没有面向用户的私有社区成员入口。

[演进记录索引](roadmap/README.md)
