# Widget

> 状态：in-progress

宿主页面加载 loader，再挂载独立 Shadow DOM runtime。更改 embedding 命令时检查加载前队列及挂载后的消费行为。 [Loader](../../frontend/widget/src/loader/index.ts) · [命令队列测试](../../frontend/widget/test/commandQueue.test.ts) · [运行时测试](../../frontend/widget/test/runtime.test.ts)

Widget 是可嵌入外部页面的独立前端应用。mock-first runtime、embedding protocol、构建产物和 demo 已完成；
原型范围见 [Widget V1](roadmap/embedded-runtime.md)。Dash 安装代码、公开安装 ID 与匿名 GraphQL 读取、四个公开 tab 和 Landing 首次真实接入见[实施评审稿](roadmap/landing-integration.md)。

Dash 的环境采集开关默认关闭。开启后，发言可附浏览器和操作系统类别、视口宽高。宿主可在已有安装脚本上填写 `data-app-version="2.4.1"`，用于记录发布版本。应用版本最多 64 个字符，允许英文字母、数字、点、下划线、加号和连字符。仅有该发言读取权的社区管理员可查看环境详情。

目标路由已确认：Landing 等自家页面的业务请求走 `/graphql`，嵌入的 Widget 走 `/api/graphql?widgetId=<public_id>`。Widget 校验安装与来源，支持匿名浏览公开内容。[实施与验收](roadmap/landing-integration.md)

页面标注分两阶段规划，先用版本化桌面宿主页和本地模拟输入框验证截图、对象身份与草稿，再接入生产身份、资产交付和帖子与回复的持久化。交互、数据归属与验收见[页面标注方案](roadmap/page-annotations.md)。

## 宿主页面上下文（标注阶段拟接入）

宿主在安装初始化后推送完整上下文；路由、当前对象或弹窗变化后再次推送。拟沿用原型的 `window.GroupherWidget('update', context)` 签名。原型目前只解析 title/url；Landing 安装基线还需接入此更新通道。下例是实施目标，不能直接作为已发布 SDK 的示例。

```js
window.GroupherWidget('update', {
  pageKey: 'orders',
  businessObjectKey: 'order-a',
  stateKey: 'refund-dialog',
})
```

静态页只需提供 pageKey。重复行在对应容器上声明 `data-groupher-object-key`，局部弹窗或面板声明 `data-groupher-state-key`；Widget 从目标向上取最近的各类键，和页面级键一起匹配。键应稳定、非敏感。关闭弹窗时重新发送当前快照并省略已退出的状态键。[上下文校验和回显](roadmap/page-annotations.md#页面与对象身份)

## 边界

- Widget 只通过公开服务合同读取或提交数据，不直接依赖其他前端应用的运行时状态；
- 可复用 `frontend/core` 的稳定 UI、GraphQL 和 Query 能力，但不能把 Community/Dash 页面组件作为公共 API；
- host 页面、身份传递、origin、CSP、尺寸与交互协议必须在实施前冻结；
- 尚未落地的能力不能在根项目 README 中描述为已发布产品。
