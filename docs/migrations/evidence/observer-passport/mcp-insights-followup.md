# F 批 · MCP Insights 反馈、处置与发布复查

## 运行合同

托管 Overview 和 Pages 的成功结果可以附带 24 小时有效的 `callRef`。Worker 验证当前 OAuth 授权与该引用，Phoenix 用调用归属摘要再次校验。反馈只接收 `missing_capability`，同调用和类别幂等，每个授权主体按 UTC 小时最多保存 10 次不同调用的反馈。调用尚未入库时可重试。反馈从调用的留存中级联清理，主体配额独立过期，平台 API 不返回主体摘要或引用。

`mcp.insights.read` 允许读取 Overview、Traces、Feedback 及 Findings。`mcp.insights.manage` 依赖读取权限，用来变更处置状态和维护 CMS 关联。状态变更记录版本，过期写入被拒绝。旧版本和处置前发生、之后入库的证据留存可查。新版本达到相同规则阈值后由管理员复核并重开。版本对照使用同一时间窗及入库截止点，样本不足或证据过期分别表示。

产品关联要求目标社区写权限。管理员经过签名预览后可以发布按已知工具和问题类别生成的反馈帖，或将发现内部关联到现有 Roadmap Ticket、Changelog。公开反馈不包含调用 ID、原样例、账号和内部证据。私有关联使用 CMS Command Receipt 恢复提交结果。

## 本地验证

- Worker 的 24 项测试、类型检查和 Codex CLI OAuth 冒烟通过。真实 Worker、Auth 与 Phoenix 的隔离测试通过，覆盖摘要未入库、反馈成功、幂等重投、跨授权拒绝，以及平台 GraphQL 读回。隔离测试使用合成分析供应商响应。 [真实 OAuth 与反馈测试](../../../../backend/api/test/groupher_server_web/mcp_oauth_e2e_test.exs)
- Findings 隔离回归 11 项通过。00700 上、下、再上和备份恢复验证了原行和分组唯一索引。主 Dev Hub 库应用前已创建私有本地备份。从该备份恢复到隔离库，再从 864 条迁移升级至 868 条。恢复后升级前后均有 102 个账户和 35 个社区。 [发现测试](../../../../backend/api/test/groupher_server/observer/mcp_findings_test.exs)
- 隔离采样中，参数发布对照执行 1 条 Calls SELECT，授权发布对照执行 2 条，带关闭组的扫描执行 3 条。最近一次样本耗时依次为 0.273、0.204 和 0.153、0.348 和 0.300 和 0.318 毫秒，均为 Ecto query telemetry 的数据库执行时间。
- 产品领域 4 项聚焦测试覆盖授权、保持预览后的内容、回执重放、重复关联、真实 Ticket/Changelog 目标，以及外层失败导致 Post 和关联一同回滚。Roadmap 关联从 77 条 SQL 降到 27 条，Changelog 从 73 条降到 65 条，Feedback 发布从 170 条降到 165 条。业务回执重放为 14 条，两项 Finding 的关联批量读取为 1 条。 [产品验收与完整取样](mcp-product.md)
- 同一个主 Dev Hub 中，Chrome 平台只读账号验证 Overview、Tools 合同、Feedback 下钻以及只读权限。独立管理账号验证发布对照、脱敏回归说明、Resolved、第三个版本复发、原窗口证据、人工重开与 Ignored。通过签名预览发布反馈帖后，刷新仍可读到唯一关联，通过社区站地址打开实际帖子。已关闭两个测试账号的会话、回收全局授权并归档两个专用社区。
- Dash 类型检查、13 项前端用例、GraphQL 生成物、Passport 合同和严格模块边界检查通过。通过独立 CMS 门面收口审核时发现的跨 Context 调用，GraphQL 批量回调按框架要求接收两个参数，并有列表回归断言覆盖。反馈配额写入在同一事务内持有主体行锁，回收任务和并发写入不会分离配额初始化与持有锁的过程。
- 最终后端全量回归在三个全新本地测试库合计 3,374 项通过，0 项失败，45 项跳过，1 项排除。Docs 回执测试要求测试库名包含 `test`。在满足该保护的干净库先复跑 28 项定向用例，再复跑受影响的分片。最长分片用时 272.5 秒。

01000 允许草稿 Ticket 关联保留空的公开编号，Dash 链接使用 Ticket UUID。如果升级后已建立此类关联，旧版本的非空约束无法直接恢复。恢复时使用升级前备份。

[MCP 指南](../../../mcp/README.md) · [执行主计划](../../observer-passport.md)
