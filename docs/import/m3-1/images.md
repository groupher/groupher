# Docs 图片交接合同

## 包、版本和发布

原生包不变。导入时以已核验的资源绑定，将正文顶层 `{type:"img",assetKey,children:[{text:""}]}` 原位转换为 `{type:"img",assetPublicRef,children:[{text:""}]}`。可选 id、_id 保留。正文中只存稳定引用，不存文件路径、URL、凭据或授权。导出按版本引用恢复 assetKey 与原图字节，原始摘要为 SHA-256 小写十六进制。内部链接由 A 组在目标身份分配后重建。

当前编辑器未注册图片节点。Docs 编辑器以图片为边界分段编辑，图片节点作为独立块保留。只支持顶层图片，嵌套图片、重复身份字段、额外属性、无效引用和未转换的 assetKey 必须明确拒绝，不能降级为文本或删图。图片引用采用 `asset_` 加 ASCII 字母、数字、下划线或连字符，最长 80 字符。Publisher 保留原始 JSON，按完整节点计算语义哈希。HTML 只使用 `<img data-asset-public-ref="asset_…" alt="">`，不带 src，展示端按授权上下文读取。Markdown 仅为派生产物，不用于回环。

## 资源和读取边界

M 组负责在提交事务内核验社区、资源状态、原始摘要、操作者与目标范围，建立版本引用并随快照冻结。独立保存、重放、撤权、清理和失败恢复沿用同一保护。图片不得借用公开原图入口绕过版本授权。

**读取接口**。前端使用同源 `GET /api/docs/assets/:assetPublicRef?articleId=…&workingCopyId=…` 或 `?articleId=…&snapshotId=…`。所有请求附 community（slug）和 collectionId，公开正文省略版本参数，由服务端定位当前公开头。发布预览与差异返回的 content.id 可能是工作副本或快照，需提供 versionId 作为互斥的第三种版本定位，由服务端按文章及权限精确解析，不得回退到公开头。服务端每次核对请求人、文章、版本、可见位置与对应引用。草稿与历史只允许确切版本，不能回退到公开头。成功返回原始图片字节及已验证的 MIME，私有响应 no-store。无权、缺失或错配统一拒绝。前端仅在具备完整上下文时读取，拒绝时显示不可用状态，不尝试外链或公共地址。此处为协作约定，路由与授权落地由 M 组确认。

## Phoenix 与 Assets Hub 接口

- 上传使用 `x-import-asset` 携带执行身份和资源键，原图为二进制请求体。Phoenix 在读取请求体前调用 `CMS.Import.DocAssets.authorize_upload(principal, input)`，再于事务外调用 `CMS.Import.DocAssets.stage(principal, input, bytes)`。input 是 Staging.Input.resume 的八项执行身份与 target_key、content_key、asset_key。成功返回 `{:ok, %{public_ref: ref, digest: digest, size_bytes: size}}`。首次登记分配独立随机的稳定引用和对象 ID，重试复用原值。写入前后复核当前单元和权限。Worker 校验摘要并在生成 BodyBag 前替换 assetKey。
- `CMS.Import.DocAssets.bind(job, actor, target_key, content_key, article_id, asset_keys)` 在 Writer 事务中执行。创建文章身份后、保存正文前调用，返回 `{:ok, %{asset_key => asset_public_ref}}`。正文写入通过 Assets.Refs 同步版本引用。
- `CMS.Import.DocAssets.read(site, actor, article_id, version, asset_public_ref)` 在事务外调用，site 为含集合 ID 的社区，version 为 `:public`、`{:working_copy, id}`、`{:snapshot, id}` 或 `{:version, id}`。返回 `{:ok, %{bytes: bytes, mime_type: mime, digest: digest, size_bytes: size}}`。读取前后复核授权和引用。
- `CMS.Import.DocAssets.cleanup(job)` 在事务外清理已结束或过期任务的未绑定对象。已绑定资源随版本保留。可重试的失败任务在期限内保留原图与稳定引用。定时对账调用 `cleanup_expired/0`，删除失败后下轮重试。
- Phoenix 使用 `ASSETS_HUB_DOCS_ENDPOINT` 调用 `/internal/assets/docs-import/:uuid`。PUT、GET、DELETE 分别要求 `assets:docs:put`、`assets:docs:get`、`assets:docs:delete`，服务受众为 `https://assets.groupher.com/internal`。请求携带 `x-content-sha256` 和原图 MIME，PUT 和 GET 使用原始字节。单图最多 10 MiB。当前只接收非交错、8 位灰度或 RGB PNG，可带透明通道，最多 800 万像素。未知格式和损坏数据明确拒绝。对象仅供服务端读取，删除后同一对象身份禁止再次写入。

## 验收

按原位置核对多张图片、重复引用、纯图片正文、编辑和自动保存、队列、快照、公开读取和导出。原图摘要与位置在刷新、重新发布及回环后保持一致。禁止任意 src、事件属性、跨社区引用及未授权读取。不可保真时阻止提交并展示诊断。

## 集成条件

工作树的两份 pnpm 注入副本已按 Publisher 源码同步，分别从 `backend/import` 和 `frontend/core` 加载后，纯图片正文的 bodyHash 与去临时 ID、排序后的 JSON SHA-256 一致。再次修改 Publisher 后须重新核对实际加载版本。现有 M3.0 包解码返回的图片阻断仅在资源转换、授权读取和版本写入全部可用后解除。
