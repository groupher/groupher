# Sentinel V1（已被替代）

> 本文记录该阶段的设计与验收范围。当前入口见[模块说明](../README.md)。

> 状态：superseded，2026-10-22；旧草案不再是实施合同。

自动检测名称确认为 **ReviewBot**；审核、举报和管理员待处理事项归顶层 **AlertBoard**。
当前唯一目标合同见 [AlertBoard / ReviewBot](../../../feature/alert-wall/roadmap/initial-design.md)。

旧草案中的 CMS.Moderation、默认全量 AI 初审、固定 Hono/TanStack AI 选型和不支持自定义 Prompt 等
决定不再生效；不保留平行方案。普通 Article/Comment 不引入旧版公开、新版待审；Doc 保留独立发布逻辑。

旧 Audit 删除与替代见[全链路退役](../../../migrations/legacy-content-audit-removal.md)。
本页仅保留历史链接定位，不代表 Sentinel 模块存在或需要保留兼容别名。
