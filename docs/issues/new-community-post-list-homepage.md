# 新社区主页地址为空时帖子列表渲染失败

新建社区使用含右侧栏的帖子布局时，访问该社区的 `/<slug>/post` 可得到已加载外壳和错误提示 `Community page could not be loaded`。2026-12-02 的浏览器场景中，帖子已通过 Publisher 发布，另一个用户仍无法在列表看到它。[失败运行](https://github.com/groupher/groupher/actions/runs/46692118124)

侧栏读取社区的 `homepage` 并传给链接组件。主页为空时，链接缺少目的地，SSR 抛出 `Link requires either href or route`。[帖子侧栏](../../frontend/core/unit/PostThread/ThreadSidebar/index.tsx) · [链接组件](../../frontend/core/platform/Link.tsx)

修复验收应使用主页地址为空且有一篇已发布帖子的社区，分别检查列表的首屏和前端导航，确认访客、登录用户都能打开文章。当前发布与互动场景为自己的测试社区配置主页地址。[E2E 场景边界](../e2e/README.md#场景边界)
