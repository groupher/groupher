# 本任务 secondary Dev Hub 停机恢复

状态：本地已恢复，修复与聚焦测试通过。只操作Monitor V3任务的secondary，不接管primary或其他checkout。

## 归因

公开`pnpm devhub down`报告`Hub has not fully exited; its run record was retained`，之后status/up因共享registry.lock超时。登记的真正Hub是PID57379，instanceId为8788898b-cb3c-4012-aefc-0734c1051457；PID72254是本任务local-test-browser worker，并非Hub，未结束它。

`index.finishShutdown`在HTTP关闭后开始清理运行登记，同时设置固定5秒process.exit。`releaseExitingHub`通过releaseRun的beforeRelease在registry.lock内执行逐项Portless alias清理。实际日志中list1444ms、alias264ms、alias1401ms，接下来仍有别名待处理；5秒强退会在共享锁内中断finally，留下空锁目录。该5秒预算实际覆盖了外部清理，而非仅HTTP连接关闭。

## 恢复证据与操作

恢复前确认登记PID57379已不存在、本任务Hub4321及21个已分配服务端口全部无监听。孤儿锁inode370625549、mtime为2026-12-18T12:46:14.910997Z，目录为空，与本次shutdown吻合。重新核验inode/mtime、run身份及端口后，仅将该孤儿目录原子移至本任务私有证据目录保留；没有直接删除或自动按时间抢占任意锁。

随后执行公开`pnpm devhub down`，返回stopped:true。恢复后逐值核对：本任务run删除、其他全部run未变、environment登记未变、registry.lock不存在。私有恢复前快照与隔离目录保留在忽略的`.playwright/monitor-v3/private`，不提交包含身份claim的原始registry。

公开命令日志：`.playwright/monitor-v3/be07-hub-recovery-down.log`。

## 实际修复

- shutdown的5秒timer只约束HTTP连接关闭，进入close callback后立即clear，不再中断登记及外部清理。
- Portless alias清理移到registry临界区之外；清理期间原run继续保留全部端口，清理结束后releaseRun再次核验instance及端口再提交。失败保留原run；同一实例的重试按原归属清理，不转移资源。
- CLI等待退出维持原10秒，startup维持30秒，不以提高timeout验收。别名删除采用最多4并发及allSettled，先等待同批写入者结束再释放跨Hub锁；全部归属预查、清理后复核与Portless单命令超时保留。

## 验证

control-lifecycle与environment-registry两个文件13项全绿，15.75秒。新增测试在exiting Hub的alias清理回调中读取同一registry，证明不持共享登记锁；受控alias失败后原run仍在，重试可释放。原有primary/secondary身份、端口独占、过期替代、活PID保留与并发登记测试通过。

日志：`.playwright/monitor-v3/be07-hub-recovery-tests.log`。不运行mix，不改数据库，不结束身份未核验的进程，不改其他checkout运行登记。后续公开up由主代理继续执行。

## 启动闭环

数据库操作锁释放后，公开`pnpm devhub up --full`在默认30秒startup预算内成功，返回repoRoot为本任务worktree、role=secondary、mode=full、apiVersion=1；instanceId为14da695e-9d3c-4715-9d51-8b2205324e2a，Hub ready。没有提高startup timeout，保留已有4并发alias创建。随后公开status验证登记与实例可读。首次重试遭遇正在进行的任务数据库drop/create互斥，按合同等待主代理释放后才重试，未改或移除数据库锁。

启动日志`.playwright/monitor-v3/be07-hub-recovery-up.log`，状态日志`be07-hub-recovery-status.log`。DevHub类型检查通过；Monitor文档补齐后documentation coverage checker通过。托管服务后续seed/start由主代理接续，未据Hub ready声称所有产品服务已就绪。

## 原预算与清理并发复核

CLI退出预算最终保持原10秒，startup保持30秒。`removeOwnedAliases`与创建路径一致采用4并发/allSettled；任何写入失败先等待同批结束，仍持跨Hub锁，所有权预查与删除后复核保留。最新聚焦3项通过（归属保护、创建批失败drain、删除批4并发失败drain），未以提高timeout换取成功。

BE08窗口实际停止的是尚未载入并发删除的新版本旧Hub：CLI报告retained后继续等待，最终run与全部22端口自动释放，总墙钟28.12秒，无强退/无遗留registry锁，其他环境登记完全未变。后续up加载并发优化后实际ready；没有为了性能验证再次停止正在用于验收的Hub。
