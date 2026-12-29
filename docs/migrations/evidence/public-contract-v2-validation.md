# Public Contract V2 本地验收

工作树 `docs/mcp-capability-design`，初始基线 `911e70c76` 加原有未提交改动。验收时使用本地工作树，后续按功能分批提交。生成物在提交前按仓库格式重新生成，Phoenix 对 JSON 内容做结构比较，对 SDL 做字节比较。

## 公开范围与审查

[P0 矩阵](public-contract-v2-p0.json)逐项记录 53 个旧入口、14 个对象及旧选集、参数限制、授权依据和 SQL 样本。[当前差异基线](public-contract-v2-reviewed.json)由提供方导出结果生成。核对全部目标根名称和已有 Action，未发现缺项或新增无来源操作。53 个旧入口中，文章详情和分页分别拆成 Post、Blog、Changelog、Doc 四个业务查询，合计 59 个根，含 43 个查询、16 个写入。

- API 保留 `analysisTrendsOverview`，声明 `:reporting`。API 凭据按社区 Grant 和实时权限复核。仅身份的 MCP 凭据读取同一社区的 Post 得到 403。仅凭浏览器登录或另一渠道的 Grant 无法获得权限。
- MCP 按用户名下有效社区和动作发现工具。手动写入要求客户端和源站开关同时开启。OAuth 签发限身份或指定社区 `analysis.web.read`，只读，后续授予以实际 Grant 为准。
- 公开资源使用匿名业务视图。工单的公开详情仅可读取发布内容。内部详情能读取草稿、预览及获准关联；命令可见的关联按对应动作约束。对拥有两种读取权限的同一凭据，公开入口也拒绝敏感字段、别名和片段。
- 共享 Post 查询交付同一 `postId`，可用于建单及内部关联查询。正文按 20,000 字符截断并返回 `truncated`；树和封面超限拒绝。内部更新限 `INTERNAL`，禁止传生命周期版本。
- 入口定义、签发和可见性都要复核。当前差异基线用于比较，涉及新增资源或更高敏感级别时需重新授权。使用 `pnpm contracts:report docs/migrations/evidence/public-contract-v2-reviewed.json` 检查每个受影响的操作、Action、渠道、参数和返回类型。CI 只读检查先于生成，基线更新需要审查。
- Auth 负责管理流程、模式和授权校验，Accounts 保存凭据、Grant 和管理审计。CMS 提供 Lord 成员事实、社区定位、权限上下文和事务内成员锁。Passport 计算动作及依赖。
- Monitor 拥有 `mcp_product_link` 的预览、确认、产品关联和投影。确认动作使用 CMS 通用命令事务和 Receipt，CMS 负责意图编码和回执去重，关联数据归 Monitor。监控摘要从提供方元数据取得字段范围，不记录正文、凭据和选集。

## 验收样本

授权差异检查覆盖根返回包装、默认值、嵌套参数和联合成员变更。定向验证同时覆盖临时业务 Schema 的派生、工具发现和两种选集。已提交的命令在字段解析失败时仍返回提交状态，客户端保留部分结果和错误。命令回执重放、冲突与权限回收在真实凭据测试中核对。

五个试点的复杂度检查使用当前工作树编译的 Absinthe Schema。预算为 API 和 MCP 各 3,000，普通入口 36,000。实际通道请求见[凭据测试](../../../backend/api/test/groupher_server_web/credentials_test.exs)，受控 OAuth 链路见[本地 HTTP 测试](../../../backend/api/test/groupher_server_web/mcp_oauth_e2e_test.exs)。

| 请求         | P0 SQL 次数 / 耗时 ms | V2 SQL 次数 / 耗时 ms |
| ------------ | --------------------: | --------------------: |
| 公开工单     |             17 / 21.7 |             16 / 15.5 |
| 内部工单分页 |             36 / 36.8 |  38 / 29.8，37 / 29.4 |
| 创建工单草稿 |            95 / 148.0 |             93 / 45.9 |
| 同号重放     |             44 / 44.9 |             42 / 25.3 |
| 内部更新     |             51 / 16.1 |             53 / 10.4 |

每项为单个 ExUnit 请求进程的 SQL 计数与总耗时。最后一次 86 项定向回归中，公开工单、内部分页两种选集、建单、重放、内部更新分别为 16、38、37、93、42、53 条，耗时分别为 23.2、29.9、29.4、205.7、26.7、13.0 ms。内部分页 V2 分别选择 ID、标题和关联账号、分页信息，旧选集包含更多工作流字段。公开工单选择同一组字段，V2 夹具增加未发布修改。写入选集也有差异，样本不适用于延迟或 SQL 严格预算，未采集异步任务和浏览器总量。

## 本地运行与限制

- `pnpm contracts:check` 通过，重复生成后差异为空。差异检测 5 项、MCP 60 项、Workspace 凭据与 Insights 29 项及后端定向 86 项通过。MCP 构建及 Workspace 类型检查通过。Codex CLI 和官方 SDK 分别完成本地 OAuth 登录并调用六个工具，Worker/KV 授权和撤销用例通过。
- GraphQL 静态合同、生成物与入口扫描通过。复杂度回放覆盖普通入口 504 个场景、API 2 个、MCP 5 个，均符合预期。后端风格、Context 与文档检查通过。
- 传统 Playwright 凭据用例的 checkout guard 拒绝次级工作树。已使用 Dev Hub 为本工作树创建并迁移独立开发库，使用本地 pnpm 缓存离线补齐依赖。隔离 Hub 启动时 `groupher-mcp-design.localhost` 解析返回 `ENOTFOUND`，未启动产品服务，未执行真实浏览器流程。系统 hosts 同步需另行授权。主工作树仍使用原有运行环境。

## 后端全量复验

执行 `mix test --exclude skip_ci --max-cases 8 --no-color`。第一轮 441.1 秒，4,328 项通过、12 项失败。修正 API 监控的渠道过滤、根片段准入和监控测试入口的正式管线。第二轮随机种子 192869，耗时 458.1 秒，4,332 项通过、8 项失败、148 项跳过、136 项排除。第一轮 12 个 API 监控失败均已通过。

第二轮失败用例在同一工作树的隔离测试库按行号串行复跑，8 项仍失败。现有证据如下。

| 用例                                | 数量 | 复验现象                                                                    |
| ----------------------------------- | ---: | --------------------------------------------------------------------------- |
| `Search.IndexOwnershipTest`         |    1 | 删除 `writer_state` 时触发外键约束，库内有 12 条 `external_attempts` 引用   |
| `CMS.SearchArtiments.RevisionsTest` |    4 | 清理 `binding_instances` 时触发外键约束，`post_publications` 引用实例 6772  |
| `MemberPreviewCacheTest`            |    2 | 处理后一条预览进度仍为 0。库内有 26 条未完成缓存记录，每批最多领取 25 条    |
| `CMS.Press.InvalidationTest`        |    1 | 补扫两次后目标任务数为 0，定向重跑的日志显示两次共修复 200 条，达到两批上限 |

以上为现有测试库观测结果，尚需在空库确认因果。工作树数据库守卫只允许已登记的测试库，未重置现有库，未改动这些测试或业务逻辑。后续空库和浏览器结果见文末。

### 空库复验条件

[双工作树历史实测](../../architecture/dev-hub-multi-worktree.md#L172)使用旧版 checkout 和一次性 PostgreSQL。当前[工作树守卫](../../../backend/api/config/linked_checkout_guard.exs#L105)要求次级 checkout 的目标匹配已登记库名、127.0.0.1 和 5432，并在[环境检查](../../../backend/api/config/linked_checkout_guard.exs#L188)拒绝不同的测试库名、端口、连接覆盖和 CI 环境。[测试配置](../../../backend/api/config/test.exs#L60)使用核验后的目标。Dev Hub 的数据库命令仅支持 dev 和 test 两种用途。

[Seed 隔离脚本](../../../scripts/test-local-seed-isolated.py#L54)先复制后端源码、依赖和构建缓存到临时目录，[测试入口](../../../scripts/test-local-seed-isolated.py#L147)只运行 Seed 及发布配置专项。当前任务限定本工作树，未使用临时源码副本，未改登记或现有数据库。未找到支持同一登记工作树并行使用另一空库的全量测试入口。

### 发现实验复验

在第二轮全量测试后补充发现实验只读限制。实验和手动写入开关同时打开时，手动 MCP 和 OAuth 均拒绝实验写入。关闭实验开关时，两者也拒绝实验读取。API 始终拒绝实验入口。现有 `mcpCommunityCapabilities` 保留独立额度、社区和权限校验，正式 SDL 和元数据均不包含该入口。发现实验、公开合同及 OAuth 定向回归共 10 项通过，耗时 6.5 秒。此前的全量结果来自该补丁之前。

### 独立测试库与 Chrome 复验

经授权重建 `groupher_mcp_design_689bade57e8b718e_test`。原 8 个失败用例在空库串行运行全部通过，耗时 5.6 秒。全量运行耗时 631.9 秒，4,338 项通过，3 项失败，148 项跳过，136 项排除。两条缓存用例与一条 Search 用例在全量期间再次遇到前序数据。

缓存和预览测试按目标类型、标识和作用域领取自身夹具任务。Search 用例在 Sandbox 中按目标索引的逻辑键先清理引用，再模拟控制行缺失。三项在已有积压的库中定向复验全部通过，耗时 3.6 秒。

已同步本工作树 hosts，在隔离 Dev Hub 运行 Workspace。通过真实 Chrome 验证 MCP 参数错误、产品关联及人工处置、API 与 MCP 独立授权候选项。前两项耗时 36.4 秒，授权项耗时 19.5 秒。测试使用 `home` 社区和独立账号。完成后停止次级 Hub。

最后两轮均从重建的独立测试库开始。第一轮耗时 504.3 秒，4,337 项通过，4 项 Search 重建失败。修复 Sandbox 夹具的清理顺序，先清理 PostPublication 再清理 BindingInstance。该模块 15 项复验通过。

最终执行 `mix test --exclude skip_ci --max-cases 8 --no-color`，耗时 472.8 秒，共 4,625 项，4,341 项通过，0 项失败，148 项跳过，136 项排除。P8 本地验收通过。

## P9 终审修复

- 服务端为工单正文增加读取视图约束。对照上一版差异基线，16 个写入口各移除 `Ticket.plainText`，其他操作、参数、动作和渠道一致。真实 HTTP 测试用同一张有未发布正文的工单验证公开、内部和仅有 `ticket.transition` 的写凭据。首次禁止选集无写入、无 Receipt，合法写入后同号禁止选集仍被拒，换合法选集重放只保留一条 Receipt 和同一工作流版本。
- MCP 按响应键合并重复子选集，覆盖多层列表、别名、具名及内联片段。条件指令在请求构造时拒绝，测试断言写请求未发送。
- 默认读选集按可见字段、参数和递归路径限定，最多三层、24 个字段。写入只选直接标量。以生成目录的实际选集回放公开与内部看板、时间线、评论分页、分析概览和页面分析六个 HTTP 请求。OAuth 模拟响应补齐概览的 `summary`、`range` 和 `chart`。
- 后端定向 63 项、MCP 65 项、前端 29 项通过。MCP 构建、Workspace 类型检查、合同只读检查及后端风格检查通过。Codex CLI 和 SDK 分别调用六个工具，Worker/KV OAuth 及 Phoenix OAuth 回归通过。P8 的真实 Chrome 结果见上节。

- GraphQL 静态合同和生成物检查通过。复杂度回放普通 504 个场景、API 2 个、MCP 5 个，均符合预期。
- 重建本工作树独立测试库后执行 `mix test --exclude skip_ci --max-cases 8 --no-color`，耗时 450.5 秒，4,342 项通过、0 项失败、148 项跳过、136 项排除。P9 的浏览器相关回归为 Workspace 类型检查和定向测试，真实 Chrome 验收记录来自 P8。
