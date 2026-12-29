# Features

> 状态：current

本目录按主要业务能力和完整逻辑链路组织文档。一个 Feature 可以同时覆盖前端交互、
后端 Context、GraphQL、数据模型、权限、生命周期和测试，不再按技术层拆分。

- [`alert-wall/`](./alert-wall)：审核配置、举报、处置和风险项读取。
- [`activity/`](./activity)：业务事件、产品活动日志与审计面。
- [`analysis/`](./analysis)：Article 业务指标事件、小时趋势与产品查询。
- [`article/`](./article)：内容身份、WorkingCopy、Snapshot 与引用关系。
- [`artiment/`](./artiment)：Article / Comment 类型、互动能力匹配与领域命令边界。
- [`community/`](./community)：Community 成员、计费和产品能力。
- [CMS 展示快照](display-snapshot/README.md)：冗余展示字段的读取、缓存与刷新。
- [`docs/`](./docs)：Docs Tree、Snapshot、Cover 和 ID 模型。
- [`front-desk/`](./front-desk)：顶层资源单条读取、全局入口与领域委托边界。
- [`gate/`](./gate)：读取范围、操作准入和 typed context。
- [`interaction/`](./interaction)：Upvote、Collect、Emotion 与同步读取投影。
- [`view-tracker/`](./view-tracker)：Article 有效阅读的身份识别、分类、去重与计数。
- [Landing](landing/README.md) 记录公开首页的入口与演进。
- [`lifecycle/`](./lifecycle)：资源状态、转换和 blocker。
- [Messaging 用户消息](messaging/README.md)说明通知、提及与账户收件箱的当前路径和后续规划。

- [`post/`](./post)：Post 合同、Solution 与 Merge。
- [`tickets/`](./tickets)：工作状态、来源 Post、读写与可见性。
- [`reporting/`](./reporting)：举报事实与审核聚合。
- [Subs 主动订阅](subs/README.md)规划社区选项、资源与话题订阅，尚未实施。

- [`search/`](./search)：搜索链路与重构。
- [`spark/`](./spark)：跨渠道反馈信号的概念设计，尚未实施。
- [`wallpaper/`](./wallpaper)：编辑、保存、SSR、渲染和导出。
