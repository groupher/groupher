# D1 路径差异与分散退化

> 状态：已完成本轮诊断，最终三轮结论见 [comparison](comparison.md)

## 已确认的源码差异

G1源自G0-dev（27025a975），G0-sql（b5735d348）是该提交的后继。原实验Boundary没有自动继承后继源码的GraphQL FrontDesk及CommandResult优化。下表是源码结论，性能影响须由新增对照判断。

| 节点 | G0-dev | G0-sql | 原G1 | 类别及验证方向 |
| --- | --- | --- | --- | --- |
| 共用实验Endpoint/Execute | 原Schema，正式身份/预算 | 原Schema，正式身份/预算 | 实验Schema，同Execute和预算 | 全组原A0使用同Plug执行器，无真实网络监听 |
| 身份/Passport | Context及fresh_user | 相同相关源码 | 相同 | JWT签发属测试夹具；真实校验及用户读取保留 |
| FrontDesk | post默认详情 | post的identity视图 | 默认详情 | **未继承优化**：加载正文/作者/资产/标签/状态等并非此写入选集必需 |
| Gate及Fact条件写入 | post_upvote_query、INSERT/DELETE RETURNING | 同Gate/Fact机制 | 沿用实际Gate/Persist | 不跳过授权、生命周期和绑定条件，不削弱零行复核 |
| Command/Receipt | 现行pipeline及Receipt | 相关源码相同 | 现行pipeline及Receipt | 认领/确认/恢复/超时设置及命令日志保留 |
| 同步投影/Analysis/Outbox | 现行同步写入 | 现行同步写入 | 不写入 | 有意的G1架构边界；缺可靠事件，非可发布实现 |
| ArticleStats | Bindings.get后再次定位Community，再读快照 | Binding/Community/Stats融合查询 | 调旧CommandResult | **未继承优化**；公共快照和绑定错误语义须保持 |
| 私人状态 | 完整viewer_state，含预览及未选中字段 | article_command_state单快照 | 完整viewer_state后额外Fact存在读取 | 前序优化遗漏 + 事实状态的必要修正；不能直接省略Fact而读陈旧Bitmap |
| G3/G4追加published_stats | 无 | 无 | G1没有 | 原约34SQL来自G4成本样本，不能直接当G1逐请求计数 |
| 外层Repo.checkout | 原正式负载覆盖连接构造及整次响应 | 同左 | 同左 | 共同工具边界；它限制Ecto并行preload，须单独观察，不能全归因业务 |
| 返回字段/序列化 | 固定完整选集 | 同选集 | 同选集 | 用真实SQL和时间线确认隐式访问；字段不一致的对照只作诊断 |

## 已执行的串行详细采样

原Endpoint的首次有效点赞：G1共32条Ecto语句，G0-sql共19条，均含测试连接签发及事务控制；本轮后台关闭，只用于请求归因，不是正常吞吐比较。G1另有40次连续有效加撤及重放/拒绝断言通过。详细追踪会增加耗时，其延迟不能当正式性能窗口。

约34条原证据实际是G4：包括可靠事件INSERT和额外published_stats查询；本轮须完成独立计数后再汇总业务SQL、事务控制和测试开销。不同用户的首次活动更新、同用户后续请求分开记录。

## 新增单变量路径

| 变体 | 对前一个变体唯一变化 | 目的 |
| --- | --- | --- |
| original（D1-B） | 原Boundary及默认详情保留 | 复现原G1；另核对新共用执行器无额外SQL |
| identity | 仅FrontDesk view改identity | 单独验证已存在的轻量定位能力 |
| stats | identity基础上换SQL版公共Stats融合读取 | 单独验证公共结果组装 |
| combined（D1-C） | stats基础上换SQL版私人command_state；仍额外读取Fact | 同时保留前序合理优化与G1的Fact状态语义 |
| fact_fused（D1-D） | 将额外Fact exists并入私人快照的同一查询 | 不复用命令时可能已过期的状态，不牺牲并发读回 |

原A0代码和窗口保持原状。所有新代码只由性能测试显式require，公共Stats和私人状态版本仍分别观察，不添加可靠事件或正式消费者。尚未宣布任何候选为最终最小路径。

本轮最终配对、预算与正确性核验见[最终诊断](comparison.md)。
