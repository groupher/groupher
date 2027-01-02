# 前端原生测试模块审查

审查基线为 `a8785e7ce` 的 401 文件、2106 用例。逐文件原始登记由 `frontend-test-audit.mjs` 生成，包括每个运行用例的完整名称、源码摘要、expect 行号、mock 数、删并保留决定。清单生成不等同人工审查；本文记录按模块核对行为和候选源码后的判断。所有删除只针对展示或实现细节；没有把同名 E2E 当成完整等价证明。

## 模块取舍

| 模块            | 原文件/用例 | 实际核对与决定                                                                                                                                                                                                  |
| --------------- | ----------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Auth 协议       | 11/121      | 保留重定向、cookie、provider admission、注册、验证邮箱同意和会话协议。登录主路径不能代替非法回调、身份绑定和协议错误分支。                                                                                      |
| Apply           | 2/7         | 保留申请、logo 上传与协议边界；41 个全栈场景没有覆盖申请提交的全部输入与失败分支。                                                                                                                              |
| Community 应用  | 15/90       | 保留 preview 路由、公开路径、缓存头、受限资源、文章边界和 SSR 错误处理；真实页面读取只覆盖成功及特定不可用路径。                                                                                                |
| Core app        | 1/8         | 保留 Phoenix token 边界。它验证协议输入，不能由页面成功登录替代。                                                                                                                                               |
| Core config     | 1/2         | 保留 SVG hydration 的重复 ID 检查，区别于只检查页面可见。                                                                                                                                                       |
| Core constant   | 1/2         | 保留缓存约束。它是共享查询行为合同，不是展示文案。                                                                                                                                                              |
| Core hooks      | 35/114      | 删除 Primary/Accent 两个固定 COLOR.CUSTOM 返回值断言。保留 autofocus 开关、outside-click 多 ref、SSR 初始时钟、卸载清理、主题切换、分页、Gate 与导航过滤；这些是独立分支。                                      |
| Core lib        | 34/213      | 保留格式化、颜色/角度、Wallpaper codec、GraphQL 请求、主题、草稿历史及 SSR 工具。覆盖输入转换、边界值和异常；不存在对应的逐输入 E2E 等价集。                                                                    |
| Core platform   | 2/17        | 保留 router-neutral 链接和路由解析，包括 query/hash 与非法路径；导航 E2E 只验证部分实例。                                                                                                                       |
| Core query      | 36/237      | 保留账号隔离、迟到响应、revision guard、未知回执、重试、乐观更新、分页 viewer 状态及失效范围。大量 mock 用于确定性模拟乱序与丢响应，不能因 mock 多而删除。                                                      |
| Core render     | 11/41       | 保留渲染器、GPU 降级、静态 Wallpaper 与 Marker 数据边界；浏览器主路径不枚举设备能力和错误组合。                                                                                                                 |
| Core routes     | 1/5         | 保留 Community preview 路由合同，不把公开/受限资源入口混同。                                                                                                                                                    |
| Core schemas    | 2/207       | 保留 schema 与字段参数矩阵。用例多但集中在两个文件，覆盖类型/协议组合；E2E 不具备等价枚举。                                                                                                                     |
| Core shell      | 4/8         | 保留主题监测、settled Wallpaper、背景及主表面的条件行为。它们核对状态组合，不只验证组件能挂载。                                                                                                                 |
| Core stores     | 16/42       | 删除 Article store 通用 commit 布尔赋值。Community hydration、ArticleList 按键更新和 Locale 状态转换合并到 projections.test.ts，原三项行为保留；其他 provider 生命周期和隔离测试保留。                          |
| Core UI         | 29/86       | 删除 HomeLogo 纯挂载文件、LogoList 首项静态 href/src/分隔符。保留 LogoList hover 文档入口、Clipboard 异步拒绝、Dialog 背景隔离、QR 延迟加载、图片/Observer 降级、IME/分页和账号操作。                           |
| 公共业务组件    | 54/163      | ViewsCount 与 ArticleBaseStats 合并；保留“未测量不伪造数值”和已测量数值，移除 class 断言。保留 Doc pins 无 Group、嵌套折叠、评论深链接、身份去重、错误 live-region、来源标记与订阅回执。                        |
| Dsb 其他业务    | 31/158      | 删除 useDsbSalon opacity class 和 Post 菜单静态数组断言。SavingBar 删除三项文案/图标/布局参数断言，保留 saving/取消状态。保留 Admin 权限扩展、Tags 排序失败、跨群草稿、导航取消、凭据过期及延迟请求隔离。       |
| Appearance      | 18/54       | 删除 FloatBackground 和 Kanban 卡片 salon 的静态高度/class 测试。保留布局选择器字段映射、Boards toggle/cancel 恢复、Theme Demo 隔离、Wallpaper 发布顺序、取消/清理失败及版本缓存。主题 E2E 不覆盖这些独有分支。 |
| Docs 编辑与发布 | 48/259      | 保留编辑/AST、递归 DnD、图片 roundtrip、Queue 权限、版本冲突、unknown command、429/502、撤销访问、迟到保存及导入插入位置。大量 mock 是复现多作者与传输故障的工具；现有 Doc read/marker 场景没有等价覆盖。       |
| Logger          | 5/39        | 保留 UTC 半开区间、31 天限制、UTF-8 长度、IME Enter、非法 UUID/Job ID、pointercancel/blur、刷新游标和账号绑定。Monitor E2E 不枚举这些交互边界。                                                                 |
| E2E 配置合同    | 1/6         | 保留 webServer/端口/配置合同，防止测试自身启动错误服务。                                                                                                                                                        |
| Icons           | 1/9         | 保留图标公共导出与协议合同。其他场景只使用部分图标，不能替代完整接口核对。                                                                                                                                      |
| Landing         | 6/13        | 保留 coverLoop 几何与循环、tile motion、首屏 bootstrap、场景背景和 appearance CSS 序列化。它们是业务计算，不能视为静态文案。                                                                                    |
| Widget          | 3/18        | 保留 loader、runtime、annotation 的协议和状态边界。安装配置场景不等于 Widget 内核异常路径。                                                                                                                     |
| Workspace 应用  | 29/160      | 保留账户边界、投影 provider、服务端错误封装、发布/导入委托、端点及鉴权配置。真实配置保存与读回只覆盖部分请求形状，不能替代异常映射和拒绝分支。                                                                  |
| Dev Gateway     | 4/27        | 保留路由、origin、cookie 和代理协议边界；这些不是可删除的前端展示测试。                                                                                                                                         |

## 删除与合并的行为边界

总计删除 12 个用例：HomeLogo 1，LogoList 静态项 1，SavingBar 展示项 3，Primary/Accent 固定 token 2，DsbSalon class 1，FloatBackground class 1，Kanban salon class 1，Post 静态菜单 1，Article 通用赋值 1。

五个原文件合并为两个文件，保留六个用例：三个 store 投影用例和三个 stats 展示状态用例。合并不引入 E2E 替代，也没有删除未测量值与已测量值的区别。删重后的验收基线为 390 文件、2094 用例；随后新增真实 Tippy 主题切换生命周期回归，当前原生清单为 391 文件、2095 用例，最终执行证据另行核销。

`workspace.appearance.publish` 实际验证保存前后 CSS 主色变化、重载后持久化及访客读回；`workspace.appearance.denied` 验证无权限用户不能发出主题写请求；`workspace.appearance.discard` 验证取消后不持久化。只有这些已断言行为被视为现有覆盖，不能据此删除其他布局、发布失败或并发恢复测试。

## 证据和限制

原始证据文件名为 `round3-frontend-test-audit.json`，包含全部 401 文件和 2106 个运行身份；不是抽样清单。生成器保留每条 expect 的原始行号，便于从具体行为回到源码。它的模块标签是索引，本文的行为取舍才是审查结论。

本轮没有证明 41 个浏览器场景逐分支覆盖全部保留单测。因此没有继续机械删除交互、mock 或异常测试，也没有新增同量 E2E。审计结论是这些独有边界保留，不是“已证明不存在任何未来可精简项”。最终运行结果应使用集成负责人保存的 390/2094 报告，不以此前 400/2101 的报告替代。
