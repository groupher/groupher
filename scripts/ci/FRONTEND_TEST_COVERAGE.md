# 前端测试覆盖取舍

完整 401/2106 模块审查、12 项删除及五并二行为保留见[模块审查](FRONTEND_TEST_REVIEW.md)。本页保留首轮展示断言和 41 场景对照，首轮数量不是最终数量。

本次按用户批准的 E2E 优先原则审核现有 registry 的原生场景。表中仅说明场景已覆盖的业务行为；同名场景不代表覆盖每个单测分支。没有等价证据的权限、异常恢复、缓存、协议及算法测试保留。未增加补数 E2E，也没有删减后端业务测试。

## 已删除的纯展示断言

| 测试                                             | 取舍及保留边界                                                                                                                                                               |
| ------------------------------------------------ | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `ui/HomeLogo/index.test.tsx`                     | 删除仅检查无 provider 渲染及静态图片名称的测试文件；不是独立业务边界，不宣称现有 E2E 检查该图片名称。                                                                        |
| `ui/LogoList/index.test.tsx` 首项                | 删除 href/src/分隔符/后缀的静态传参断言；保留真实 hover 后 tooltip 和文档链接交互。                                                                                          |
| `unit/DsbThread/SavingBar/index.test.tsx` 前三项 | 删除纯文案、图标和布局选项断言；保留 saving 时隐藏取消及 aria-busy 行为。`workspace.appearance.publish/discard` 覆盖真实保存/撤回流程，但不宣称覆盖每种 SavingBar 展示参数。 |

以上删除 1 个文件、5 个测试；没有以配额扩大删除。Facepile 身份去重、Menu 延迟 QR 加载、Img 延迟/点击语义、实时指标降级、Upvote/EmotionSelector 错误 live-region 等虽体积小，仍保留独有边界。Docs Queue、账户 Drawer、Inbox 与缓存/重试单测均保留，现有 E2E 没有证明全部异常分支。

## 现有原生场景逐项对照

| 场景键                                    | 当前业务覆盖与单测边界                                                      |
| ----------------------------------------- | --------------------------------------------------------------------------- |
| `community.about.read`                    | 真实页面读取/搜索；保留算法、数据映射及该场景未断言的异常边界。             |
| `community.account.inbox-isolation`       | 真实角色/私密数据隔离；保留单测中的缺失权限、身份漂移及拒绝分支。           |
| `community.account.inbox-private-edit`    | 真实角色/私密数据隔离；保留单测中的缺失权限、身份漂移及拒绝分支。           |
| `community.account.inbox-private-post`    | 真实角色/私密数据隔离；保留单测中的缺失权限、身份漂移及拒绝分支。           |
| `community.account.inbox-private-ticket`  | 真实角色/私密数据隔离；保留单测中的缺失权限、身份漂移及拒绝分支。           |
| `community.changelog.read`                | 真实页面读取/搜索；保留算法、数据映射及该场景未断言的异常边界。             |
| `community.doc.read`                      | 真实页面读取/搜索；保留算法、数据映射及该场景未断言的异常边界。             |
| `community.kanban.read`                   | 真实页面读取/搜索；保留算法、数据映射及该场景未断言的异常边界。             |
| `community.post.comment-page`             | 真实发布/互动及多角色读回；保留乐观状态、失败恢复、分页与并发算法。         |
| `community.post.detail.ssr`               | 真实 SSR HTML/隔离与异常降级；保留协议及缓存边界。                          |
| `community.post.detail.ssr.subscriber`    | 真实 SSR HTML/隔离与异常降级；保留协议及缓存边界。                          |
| `community.post.detail.ssr.unavailable`   | 真实失败/恢复或撤回；保留并发、重试上限、缓存一致性及独有错误分支。         |
| `community.post.detail.vote-roundtrip`    | 真实发布/互动及多角色读回；保留乐观状态、失败恢复、分页与并发算法。         |
| `community.post.discussion`               | 真实发布/互动及多角色读回；保留乐观状态、失败恢复、分页与并发算法。         |
| `community.post.list.vote-roundtrip`      | 真实发布/互动及多角色读回；保留乐观状态、失败恢复、分页与并发算法。         |
| `community.post.no-homepage`              | 真实页面读取/搜索；保留算法、数据映射及该场景未断言的异常边界。             |
| `community.post.read`                     | 真实页面读取/搜索；保留算法、数据映射及该场景未断言的异常边界。             |
| `community.search.owned-articles`         | 真实页面读取/搜索；保留算法、数据映射及该场景未断言的异常边界。             |
| `workspace.activity.read`                 | Workspace 真实配置/导航及读回；纯展示断言可删，权限及保存状态合同继续保留。 |
| `workspace.appearance.denied`             | 真实角色/私密数据隔离；保留单测中的缺失权限、身份漂移及拒绝分支。           |
| `workspace.appearance.discard`            | 真实失败/恢复或撤回；保留并发、重试上限、缓存一致性及独有错误分支。         |
| `workspace.appearance.publish`            | Workspace 真实配置/导航及读回；纯展示断言可删，权限及保存状态合同继续保留。 |
| `workspace.cms.settings-return`           | Workspace 真实配置/导航及读回；纯展示断言可删，权限及保存状态合同继续保留。 |
| `workspace.docs-marker.update`            | Workspace 真实配置/导航及读回；纯展示断言可删，权限及保存状态合同继续保留。 |
| `workspace.info.update`                   | Workspace 真实配置/导航及读回；纯展示断言可删，权限及保存状态合同继续保留。 |
| `workspace.kanban.rename`                 | Workspace 真实配置/导航及读回；纯展示断言可删，权限及保存状态合同继续保留。 |
| `workspace.monitor.api-record`            | Monitor 真实入口及资源；保留数据转换、排序、协议和不可稳定触发的失败分支。  |
| `workspace.monitor.credential-lifecycle`  | Monitor 真实入口及资源；保留数据转换、排序、协议和不可稳定触发的失败分支。  |
| `workspace.monitor.credential-options`    | Monitor 真实入口及资源；保留数据转换、排序、协议和不可稳定触发的失败分支。  |
| `workspace.monitor.finding-record`        | Monitor 真实入口及资源；保留数据转换、排序、协议和不可稳定触发的失败分支。  |
| `workspace.monitor.mcp-record`            | Monitor 真实入口及资源；保留数据转换、排序、协议和不可稳定触发的失败分支。  |
| `workspace.monitor.narrow-locale`         | Monitor 真实入口及资源；保留数据转换、排序、协议和不可稳定触发的失败分支。  |
| `workspace.monitor.overview`              | Monitor 真实入口及资源；保留数据转换、排序、协议和不可稳定触发的失败分支。  |
| `workspace.monitor.permissions`           | 真实角色/私密数据隔离；保留单测中的缺失权限、身份漂移及拒绝分支。           |
| `workspace.monitor.platform-mcp`          | Monitor 真实入口及资源；保留数据转换、排序、协议和不可稳定触发的失败分支。  |
| `workspace.monitor.runtime-status`        | Monitor 真实入口及资源；保留数据转换、排序、协议和不可稳定触发的失败分支。  |
| `workspace.monitor.settings-return`       | Monitor 真实入口及资源；保留数据转换、排序、协议和不可稳定触发的失败分支。  |
| `workspace.monitor.source-retry`          | 真实失败/恢复或撤回；保留并发、重试上限、缓存一致性及独有错误分支。         |
| `workspace.navigation.permissions`        | 真实角色/私密数据隔离；保留单测中的缺失权限、身份漂移及拒绝分支。           |
| `workspace.seo.update`                    | Workspace 真实配置/导航及读回；纯展示断言可删，权限及保存状态合同继续保留。 |
| `workspace.widget-installation.configure` | Workspace 真实配置/导航及读回；纯展示断言可删，权限及保存状态合同继续保留。 |

当前 registry 含 41 个唯一 E2E 场景键；执行时仍以 Playwright 原生 inventory 为准，新增键自动进入全量覆盖，历史数量不作为允许遗漏的白名单。

## 验证

删减后的 LogoList 与 SavingBar 测试在本地通过（2 文件、2 测试）。完整 CI 使用原生清单核销所有保留文件；本文不宣称浏览器在本地已运行。
