---
name: content-publisher
description: 审计、设计、实现或排查 Groupher 的富文本发布流程，涉及浏览器或导入器命令、可信 Node 环境生成 BodyBag、服务与用户委托鉴权、Phoenix GraphQL 命令、版本冲突和草稿同步。只读渲染、仓库或站点的批量导入编排不适用。
---

# 富文本发布

原始 Plate 或 Markdown 输入经过同一条可信路径，生成规范化内容并持久化。

## 当前契约

- 先读 `docs/architecture/content-publisher.md`，以它作为跨应用契约的依据。
- 查 Import Content 演进历史或转换器边界时读 `docs/import/article-publish-import-refactor.md`。当前的 Publisher 契约仍以上述架构文档为准。
- 查命令重放和恢复时读 `docs/architecture/cms-command.md` 和 `cms-command-confirmation.md`。
- 只有涉及正文、资产关系的版本归属时，才读 `docs/feature/article/working-copy-snapshot-target.md` 和 `docs/assets-hub/README.md`。

## 必须保持的约束

```text
携带原始 Plate / Markdown 的命令
  -> 同源的可信 Node 路由
  -> @groupher/content-publisher 生成规范化 BodyBag
  -> 固定的 action 适配器 + 服务能力授权 + 用户委托凭据
  -> Phoenix mutation / CMS 命令
  -> 在同一事务内保存正文、元数据、版本、回执和资产引用
```

- 浏览器提交原始内容和类型明确的业务数据，不生成 BodyBag，也不接收服务凭据。
- 由 action 确定内容类型、所需权限范围和固定的 GraphQL 操作。不得开放可转发任意 GraphQL 操作的代理。
- 共享包独立于传输协议。HTTP 鉴权、环境配置、服务令牌和 Phoenix 调用由宿主适配器负责。
- `body` 是运行时的规范投影。不恢复 `document` 别名、关联回退、双读或双写。
- 资产引用是由版本和资源持有的关系，不放进 `ArtimentBody` 字段。区分 WorkingCopy 和 Snapshot 的归属，并按当前 schema 核对各类资源的实际归属。
- 预期版本冲突遵循当前适配器契约，使用生成的领域 ErrorCat 错误码。区分 Article WorkingCopy、Docs 队列、Docs 队列副本和公开头版本（public head）的冲突，让客户端重新加载受影响的状态并保留未保存的编辑。其他错误不得归入版本冲突。如果远端队列副本已变更，展示当前版本，待用户明确确认后才能用本地编辑覆盖远端，或丢弃本地编辑。下次写入时再次核对修订版本。
- 回执不可用、回执过期和命令标识冲突各有不同的恢复方式。传输结果未知时，保留完全相同的命令 ID 和输入供重试，不能擅自换新 ID 重建命令。读取失败不能证明写入已提交。
- 跨运行时的 ErrorCat 错误码使用同一份生成契约，并检查生成结果是否与源定义同步。Phoenix 和 Node 消费方不得重复硬编码数值。
- 服务能力授权与委托用户授权须分别满足。`SERVICE_SCOPE_FORBIDDEN` 表示服务鉴权返回 `403`，不能按业务校验错误处理。
- Publisher 预期内的校验错误保持既定状态码、错误码和诊断信息，基础设施层的兜底处理不能将其改写为 `502`。
- 遇到 `429` 时只安排一次可取消的唤醒。如果前一次命令结果未知，先用原 ID 和原输入重试，再保存后续编辑。成功、切换目标或组件卸载时取消唤醒。
- 当 GraphQL 返回多个错误时，适配器按明确的安全、背压、冲突、领域错误优先级处理，不依赖数组顺序。

## 工作步骤

1. 沿受影响的 action 依次追踪契约与解析器、宿主路由、Publisher 规范化、固定适配器、GraphQL mutation、BodyBagTrust、Gate/Command、持久化投影、客户端恢复及相关文档。
2. 修改传输字段或错误契约时，查遍所有生成的操作和消费方，并在同一次改动中重新生成 schema 和类型。
3. 明确正文、元数据、资产引用、预期版本和 Receipt 各属于哪个事务。修正投影时一并检查其他层有无残留的回退逻辑。
4. 测试解析器和适配器的映射、Phoenix 成功与失败响应的扩展字段、命令重放、版本冲突及前端恢复。涉及自动保存时，浏览器还需覆盖保存成功、提交成功但响应丢失后的重放、冲突和限流恢复。
5. 浏览器 mock 使用可重置、带回执标识的场景。成功或冲突的行为应由场景决定，不能依赖测试执行顺序。
6. 根据改动范围运行 `make be.gen.schema`、`pnpm graphql:codegen`、`pnpm contract:graphql:generated`、相关测试、类型检查、生成契约同步检查和 `git diff --check`。
