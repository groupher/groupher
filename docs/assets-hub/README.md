# Assets Hub

> 状态：current

Dashboard 向 Phoenix 请求上传。Phoenix 校验权限和配额并签发 capability，Assets Hub 创建上传会话、接收对象并完成 finalize。开发环境默认使用本地 provider，Cloudflare 集成路径使用 R2。请求字段、身份和失败分支可从 [Hono 路由](../../backend/assets-hub/src/app.ts)、[本地上传重试与校验测试](../../backend/assets-hub/src/local-storage.test.ts) 和[本地运行时](local-runtime.md)核对。

内容保存时，Phoenix 分别登记 WorkingCopy 和 Snapshot 的资源引用。删除前先由 Phoenix 检查阻塞引用，随后由对象服务执行删除。变更资源替换或删除时，一起检查 [CMS.Assets](../../backend/api/lib/groupher_server/cms/assets.ex)、[引用与清理实现](../../backend/api/lib/groupher_server/cms/assets)和对象服务的 `/internal/assets/delete`。

例如更换正文引用时，复用 [Assets.Refs](../../backend/api/lib/groupher_server/cms/assets/refs.ex) 保存版本归属，发布冻结历史引用。修改删除规则时，分别验证[仍有引用时拒绝删除](../../backend/api/test/groupher_server/cms/assets_test.exs)和[读取草稿或历史 usage 的权限](../../backend/api/test/groupher_server/cms/assets/usage_history_scope_test.exs)。

Widget 文件完成上传后，投稿事务会绑定帖子或回复中的附件、标注原图和缩略图。对于上传已完成满七天、尚无引用的 Widget 文件，Phoenix 每十五分钟检查最早的一百项。清理先核对社区使用记录完整性、历史版本、导入、替换及保全状态，并跳过正在认领的文件。资产软删除、上传过期及对象删除 Outbox 在同一事务中提交；对象服务按 Outbox 重试交付。[清理入口](../../backend/api/lib/groupher_server/cms/assets/maintenance/widget_uploads.ex) · [引用保护与并发验收](../../backend/api/test/groupher_server/cms/assets/widget_uploads_test.exs)

排查已发布壁纸空白，可从[静态背景故障记录](../issues/wallpaper-static-background-blank.md)追到读取服务与配置。运行命令见[服务 README](../../backend/assets-hub/README.md)，媒体处理等早期目标见[演进记录](roadmap/README.md)。
