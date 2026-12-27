# 账户收件箱

登录后，账户菜单读取 ViewerMailbox 显示未读总数。打开收件箱后按通知或提及分页，使用服务端 continuation 续查。空页仍有游标时保留继续加载按钮。

列表与徽标按 accountScope 隔离。切换账号时关闭原弹窗，标读仅刷新原会话的缓存。单项标读使用 readRef，分类标读按会话和类别在当前标签页保存操作编号。请求失败或未完成时复用编号，完成后清除。

在 frontend/core 执行 pnpm exec vitest run query/inbox.test.ts ui/AccountUnit/Inbox.test.tsx。联合验收需验证跨设备标读、撤权和切号后旧缓存不可见。
