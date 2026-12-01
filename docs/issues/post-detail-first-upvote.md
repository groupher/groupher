# 新帖子详情首次点赞后渲染失败

> 状态：open

登录用户打开一篇新发布且票数为 0 的帖子详情，点击点赞。首次计数更新后，详情页显示 `Cannot read properties of null (reading 'map')`。[浏览器运行记录](https://github.com/groupher/groupher/actions/runs/46698999373)

详情的默认点赞布局在计数变为正数时遍历 `meta.latestUpvotedUsers`；如果 API 返回 null，组件默认参数不会生成空数组。[默认点赞布局](../../frontend/core/unit/Upvote/DefaultLayout.tsx)

验收时在详情页点赞、刷新并撤销，确认页面可继续使用，独立访客能先后看到 1 票和 0 票。
