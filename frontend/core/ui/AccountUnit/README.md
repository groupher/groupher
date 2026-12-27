# 账户收件箱

登录后的账户菜单使用 ViewerMailbox 显示未读总数。通知和提及各自沿用服务端 continuation。空页仍有游标时继续扫描，缺少续查位置的未完成结果视为读取失败。

摘要和列表使用 accountScope 隔离。重新打开、窗口聚焦、重连时重新读取，前台每 30 秒复核。读取失败时隐藏旧条目和未读数字，重新加载从空游标开始。切号及退出时关闭旧弹窗并移除旧账户缓存和续作记录。

单条标读使用 readRef。分类操作号仅保存在当前标签页，PENDING 或响应丢失时使用原编号。PARTIAL 表示已提交部分计数并终止本次操作，重放只返回同一计数。明确收到终态后清理编号，再次主动标读使用新编号。

当前接口仅展示授权的活动类型、时间、人数及标读状态。单条正文和来源定位等待服务端授权详情。不要把展示 ID 或 readRef 用作来源定位。

在 frontend/core 运行 pnpm exec vitest run query/inbox.test.ts ui/AccountUnit/Inbox.test.tsx stores/account/provider.test.tsx。真实跨设备标读和撤权恢复需在联合候选中复核。
