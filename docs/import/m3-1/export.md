# M3.5 Docs 导出跨端协议

接续 [原生包 v2](../m3-0/a/contract.md)、[图片交接](images.md) 和 [导出回环](../roadmap/import-export-acceptance.md)。登录用户提交集合选择，Phoenix 冻结、授权和复核，Worker 只负责生成 ZIP。包内不携带数据库主键、私有路径、凭据、审批、队列、历史或回执。

## G 组 Web 接口

业务模块为 `GroupherServer.CMS.Import.Export`。Web 按登录会话恢复 actor，按 community slug 解析社区。Web 直接调用以下三个函数，统一返回 tagged tuple。用户请求只允许 JSON body，禁止 URL 查询参数传凭据。外部 camelCase，内部 atom snake_case。

- `POST /api/docs/export/prepare` 接收 `{community,collectionIds,scope,format,excludeExternal}`，调用 `Export.prepare(community, actor, %{collection_ids: [...], scope: "public" | "draft", format: "native" | "markdown", exclude_external: boolean})`。集合 ID 非空、唯一，最多 300 个显式 UUID。返回 `%{token,expires_at,scope,format,collection_count,page_count,content_count,asset_count,dependencies,blockers,losses}`。expires_at 为 UTC ISO 字符串。dependencies、blockers、losses 是 `%{code, count}` 数组，不得返回未授权名称或路径。无阻断时 token 是有效期 10 分钟的加密凭据，有阻断时 token 为 nil。未选择排除外部依赖时，外部依赖阻断生成。重新选择或明确排除后重新准备。
- `POST /api/docs/export/download` 只接收 `{community,token}`。调用 `Export.package(community,actor,token)` 返回 `%{format,files,losses}`，files 为相对路径到原始字节的 map。打包前复核当前权限、内容版本和目录指纹。Web 在事务外调用 Worker 打包，拿到完整 ZIP 后紧接着调用 `Export.authorize_download(community,actor,token)`，仅 `{:ok,:pass}` 可交付。两次校验之间发生撤权、归档、版本变化或过期，直接丢弃结果。禁止提前输出字节、提供公开 URL、跨操作者复用或把结果放进共享缓存。所有响应设置 `Cache-Control: private, no-store`。成功响应 `application/zip`，固定下载文件名 docs-native.zip 或 docs-markdown.zip。
- Web 错误映射为 `{errorCode,retryable:false}`。400 `import_input_invalid`，403 `export_forbidden`，409 `export_stale`、`export_blocked`，410 `export_expired`，503 `export_unavailable`。所有失败都没有文件字节。令牌只用于原社区、原操作者和冻结选择，不记录到日志或导出包。无持久 Job，短期凭据可重复使用，过期重新生成。

## Worker 打包

建议由 Phoenix Web 调用 `POST /internal/import/export`，沿用 `worker:import-api` 与 `import:dispatch` 的服务鉴权。只有 Phoenix 服务可访问。JSON 为 `{format,files:[{path,base64}],losses:[{code,count}]}`。base64 为标准带填充编码，files 按路径排序。不得传递用户凭据、数据库身份或源站临时 URL。仅接受完整的 v2 清单和声明文件。Worker 复核原始文件摘要、大小和路径，禁止从外部补取资源。响应为 `application/zip` 原始字节，失败无部分文件。展开上限 100 MiB、压缩上限 50 MiB，内层原生包上限沿用 v2。传输须计入 base64 膨胀并防止超限。

原生格式不改写文件字节，保留 manifest.json、content/ 下的 Plate JSON、assets/ 下的原图。Markdown ZIP 用于交换，必须在生成前展示 losses，保留资源和导航信息并列出有损项。Worker 不能静默略过富文本、图片、Pin、共享或链接。目录、正文和资源在同一份清单中绑定，未携带的外部引用用明确排除标记替换，不访问其正文。

## 冻结与授权

公开版只读当前公开树及匹配 Public、PublicBody 的快照，逐篇核对实际社区的 Gate.scope 与当前集合正式位置。草稿版使用草稿树和有权读取的全局 D。无 D 时只取授权的当前公开基线，禁止回退到 Q 或其他集合版本。草稿需要社区 Docs 管理权及逐篇 article.read_draft。资源读取沿用 DocImageRead 的原图授权，读取前后复核确切 owner、绑定与资源摘要。普通外链或附件不能冒充私有图片。

短期加密凭据绑定社区、操作者、选择、版本指纹、到期时间。每次重新在一致读事务中计算目录版本、正式位置、正文版本和资源引用，任一变动拒绝旧凭据。单篇正文只按 Article 身份生成一次，集合、正文和节点键使用稳定的域隔离摘要，不暴露原始 ID。内部链接按已选正式位置重建，单集合外部依赖只显示数量，不展示受限内容。只支持 v2 可表示的节点，无法保真时返回明确阻断，禁止静默丢失。

## 目标地址反查

服务端反查 `/{community}/doc?collection={collectionSlug}&node={treeNodeId}`，单独解码集合 slug 和逻辑节点 ID。只匹配已选集合中的正式页。按目标位置生成 v2 的 sourceCollectionKey、nodeKey 和 contentKey。带 collection 的规范文章地址同样要求集合一致。只有唯一正式位置或本集合明确位置时才解析无集合参数的文章地址。歧义返回 ambiguous_target，集合外依赖返回 external_dependency。排除外部依赖时移除对应导航项，正文链接保留可见文本，计入 external_excluded。

内部正文链接和导航 Link 的可选 anchor 与 target 同级，保留原始 # 之后的串，不解码或再编码。非空，禁止 #、反斜线、空白及控制字符。原生包外链保留完整 URL，禁止同时带独立 anchor。Pin 无锚点表达，带锚点的 Pin 阻断导出。原图仅接受现有私有 PNG 链路。

Markdown 的 markdown_fidelity 按正文计数，提示格式转换不可逆。附加统计 rich_text、hidden、pin、shared、images、links 和 external_excluded。导出正文数限制为 1 至 300，和 Worker 归档导入入口保持一致。顶层 PNG 经原图授权和摘要检查后可导出，嵌套图片和非支持格式阻断。

每个正式页独立保留 hidden 和 unlisted 两个布尔值。共享正文只写一次，导航标志按各集合位置分别写入。原生与 Markdown 清单均保留这两个字段，任一字段变化都会使旧凭据失效。
