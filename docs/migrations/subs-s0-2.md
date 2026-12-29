# Subs S0.2 / S0.3 选择样本与首批接入范围

本轮以 `84885dbb81687f3a8dfd51b5c28bee39d9b6cc1a` 和本地[原生用例](../../backend/api/test/groupher_server/cms/communities/subscribe/subs_s0_test.exs)核对。已在 #678 合入后复验。按[迁移计划](subs.md#s0-盘点与产品边界)、[产品设计](../feature/subs/roadmap/design.md#订阅社区)及[资格合同](../feature/subs/roadmap/matching.md#渠道与授权)执行。现有 CMS 关系命令只提供增删。选择、暂停和恢复用合成状态驱动，尚无 Subs 规则持久化或生产接管。

## S0.2 隔离回读

be00 的 Dev Hub secondary 测试库，开始前 cms.communities_subscribers 为 0 行。SQL Sandbox 独立样本回滚。目标社区已有成员 C，操作者 B 另订阅 Y。每步以目标社区和 B 的实际关系回读人数、成员 ID、用户订阅计数及社区 ID。以 B 和 C 分别执行 GraphQL 详情查询，核对两社区的 viewerHasSubscribed。另以 B 的 login 读取 subscribedCommunities，确认目标随增删变化，Y 始终保留。合成选项只用于数量变化，关系从零到非零时调用 CMS.subscribe_to_community，回零时调用 CMS.unsubscribe_from_community。

| 操作         | B 关系 | 目标社区人数 | B 资料计数 | viewerHasSubscribed |
| ------------ | ------ | -----------: | ---------: | ------------------- |
| 初始 0 项    | 无     |            1 |          1 | false               |
| 首选 3 项    | 建立   |            2 |          2 | true                |
| 改为 5 项    | 保留   |            2 |          2 | true                |
| 留 1 项      | 保留   |            2 |          2 | true                |
| 暂停         | 保留   |            2 |          2 | true                |
| 恢复         | 保留   |            2 |          2 | true                |
| 取消最后一项 | 解除   |            1 |          1 | false               |
| 重复取消     | 无     |            1 |          1 | false               |

人数变化为 +1、0、0、0、0、−1、0。无变化时比较原关系行，C 和 Y 的投影成员始终保留。重复取消为合成无变化状态，未再次调用基线退订命令。S2.1 需验证真实命令重放、区间更新、失效通知、并发及投影追平。

另以公开 Post 检查当前 Gate 范围。本人可读原社区和原绑定，另一个无该绑定的社区找不到此 Post。通过 CMS.Dashboard.update_for_operations 关闭及重开 Post 模块，CMS.Communities.Enable.thread? 先拒绝后放行，关系身份及人数不变。模块关闭后的提醒排期与重开边界仍需真实 Subs 联验。

在已迁移的独立测试库执行，工作目录 backend/api。原生两项通过，连同 Home 会话与主动重放共五项通过，seed 8。

```bash
MIX_ENV=test mix test --seed 8 test/groupher_server/cms/communities/subscribe/subs_s0_test.exs test/groupher_server_web/query/accounts/account_test.exs:229 test/groupher_server_web/mutation/cms/community_subscription_test.exs
```

## S0.3 首批选项与权限

首批仅开放社区「新的讨论」的公开 Post 首次合法发布，站内单渠道。CMS 声明能力、原范围和准入，Subs 管理本人选择、关系及渠道，Messaging 负责展示及交付。S2 联验前保持关闭。其他社区选项、具体资源、话题、私有授权和邮件逐来源另行验收。直接提及独立于社区选择。

| 场景           | 冻结规则                                                                                                                                                                      |
| -------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 创建或改选     | 登录本人管理，按稳定社区 ref 限域，服务端复核社区 read Gate、模块开关及支持选项。拒绝伪造身份、跨社区、不可用选项和无有效渠道的生效配置。仅本人可读规则详情。空选择不建关系。 |
| 暂停与恢复     | 暂停保留关系、人数及已选条件，结束当前生效区间和未发资格。恢复以新区间处理随后发生。取消最后一项解除关系，再订建立新实例。仅资源或话题订阅不增加社区人数。                    |
| 模块关闭与重开 | 关闭立即停发，保留选择及关系，旧未结资格终止。重开仅对仍有权且已选中的条件开启新区间，继续尊重本人暂停。重开不增加选项、不补发旧事实。长期关闭沿用同一策略，允许本人撤销。    |
| 交付与阅读     | 只允许同一原范围内的有效 Post。发生时核验首次合法公开，执行和交付前重新核验 Gate、Lifecycle、审核、模块及原实例。已确认历史按当前权限读取。授权缺证暂缓，已证中断终止。       |
| Home 与历史    | 依 #678 取消默认建关系和退订特例，推荐、导航及会话独立。无旧关系导入，不推断邮件同意。S5 前不开放 Email，后续开启按各渠道独立起点判断。                                       |

## S1.2 联验输入

按共同决定第 9 条，CMS 维护不可复用的正 bigint 逻辑范围实例。物理行只用于定位，scope_type=binding 时 scope_ref 取逻辑实例。社区规则锁域与原触发范围分别保存。同一原范围的公开 Post 与直接 @ 共用 CMS 认领的 publication UUID、原发生时间与资格边界。编辑独立，移动与恢复不补首发。

物理行 17 从 X 迁到 Y 再回 X 时，原 X、Y、回迁 X 分别为 101、102、103。旧影响键按原社区、逻辑实例、规范目标定位，迁出终止 101 的未结资格，迟到撤销只影响 101。目标已有绑定时沿用目标实例。隐藏和恢复保留原实例，恢复扫描另取工作键并引用原锚点。S2 准备还需双连接核对真实发布事务、规则反序提交、同秒、回滚及锁等待。
