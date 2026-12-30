# @groupher/api-sdk

Groupher 的共享 API SDK。它只承载已经商定的正式业务操作：`backend/api/sdk/gql/` 中的 GraphQL 文档，以及正式 Publisher HTTP 入口 `/api/content/publish`。

Dev Hub 的 `dev/gql/`、本地私钥、`/seed/graphql`、run 账本、清理与未确认结果恢复不属于 SDK，继续留在开发工具侧。

## 宿主契约

宿主必须提供 endpoint 与本次调用所需的传输实现；凭据按每次调用传入，SDK 不保存会话。

```ts
import { createApiSdk } from '@groupher/api-sdk'

const sdk = createApiSdk({
  endpoint: 'https://api.groupher.com/graphql',
  publisherEndpoint: 'https://community.example.com/api/content/publish',
  graphqlTransport: (url, init) => fetch(url, init),
  publisherTransport: (url, init) => fetch(url, init),
})

const viewer = await sdk.viewer({ token: 'user-token' })
```

端点由宿主决定：产品请求和 Dev Hub Seed 的正式业务请求使用 `/graphql`。Dev Hub 的本地账本操作使用 `/seed/graphql`。SDK 直接请求宿主提供的地址。

| 选项                 | 说明                                                              |
| -------------------- | ----------------------------------------------------------------- |
| `endpoint`           | GraphQL endpoint，必须由宿主选择，不从工具参数覆盖                |
| `publisherEndpoint`  | 完整的 Publisher endpoint，包含 `/api/content/publish`            |
| `graphqlTransport`   | GraphQL 请求实现，默认全局 `fetch`                                |
| `publisherTransport` | Publisher 请求实现，默认全局 `fetch`；自定义 CA、回环适配由此注入 |
| `graphqlTimeoutMs`   | GraphQL 超时，默认 `120000`                                       |
| `publisherTimeoutMs` | Publisher 超时，默认 `60000`                                      |

`Credential` 为 `{ token: string }`，SDK 只在当前请求的 `Authorization: Bearer` 头中使用它，不会缓存或复用上一次调用的凭据。

## 正式操作

GraphQL：

- `viewer()`：当前用户。
- `articleWorkingCopies({ articleId, community })`：工作副本。
- Docs 导入任务的创建、查询、选择目标、确认、取消和重试，见下文。
- `createCommunity()`、`requestCommunityDestroy()`。
- `inviteCommunityAdmin()`、`decideCommunityAdminRequest()`、`updateCommunityAdminPermissions()`、`removeCommunityAdmin()`。
- `executeBusinessOperation(operation, variables, credential)`：按上面的 operation 名分派。

Publisher：

- `createArticleDraft()`、`createAndPublishArticle()`。
- `createComment()`、`replyComment()`。

Publisher 方法返回原始 `Response`，调用方继续按正式信封 `{ ok, result | error }` 解释业务结果和错误码。

## Docs 导入

使用登录用户的 Bearer 调用正式 GraphQL。任务属于社区，`jobId` 用于恢复已有任务。`commandId` 由调用方分配，同一次命令重试沿用原值。每次提交前读取最新的 `actions` 和 `planRevision`，按服务端返回的动作与版本继续。

```ts
const job = await sdk.startDocImport(
  {
    community: 'demo',
    commandId: crypto.randomUUID(),
    source: { platform: 'github', repo: 'demo/manual', branch: 'main', contentRoot: '.' },
  },
  credential,
)
const identity = { community: 'demo', jobId: job.jobId }
const review = await sdk.importJob(identity, credential)
```

归档来源使用 `{ platform: 'archive', sourceKey, artifactRef }`，引用由受信上传流程签发。分析完成且允许选择目标时，调用 `selectDocImportTargets({ ...identity, planRevision, targets, decisions }, credential)`。每个目标包含 `targetKey` 和 `sourceCollectionKeys`，并在 `existingCollectionId` 与 `newCollectionSpec: { name, slug, requestKey }` 中二选一。决定按 `targetKey` 和 `contentKey` 提交。

核对计划后用选择结果中的新版本调用 `confirmDocImport({ ...identity, planRevision, decisions, commandId }, credential)`。版本冲突时重新获取任务并复核差异。取消使用 `cancelDocImport(identity, credential)`，任务允许重试时，将当前失败代次传给 `retryDocImport({ ...identity, retryGeneration, commandId }, credential)`。同一代次响应丢失时复用原命令和代次，新失败代次使用新的命令 ID。导入只提交草稿，公开仍由 Docs 发布流程负责。

这些操作走用户会话。公开 API 和 MCP 的 Docs 范围由 [公开 SDL](../../../packages/contracts/operations/public.graphql) 及 [工具合同](../../../packages/contracts/mcp/tools.contract.json) 决定。Worker 的尝试、正文暂存和提交由内部服务处理。

## 打包

`package.json` 的 `files` 只包含 `dist/`、`gql/` 和本 README；`dev/gql/` 与任何本地私有材料都不进入 tarball。`pnpm pack` 会通过 `prepack` 构建 `dist/`，并用 `publishConfig.exports` 指向编译产物，因此 tarball 安装后不依赖 Groupher checkout：

```bash
pnpm --filter @groupher/api-sdk pack --pack-destination /tmp
```

工作区内 `exports` 指向 `src/index.ts`，便于 Dev Hub 使用 `tsx` 直接运行与类型检查。
