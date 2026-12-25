# 新增同步路径配对数据

> 状态：current

已核验18/18窗；控制器状态complete_with_negative_results。仅完整三轮配对支持最终方向判断。

总请求时间含客户端连接构造和入队至完成；dispatch排除该构造和首次checkout。单位ms。

| 场景 | 并发 | 轮次 | 组 | 有效变化/s | 总p50 | 总p95 | 总p99 | dispatch p95 | 后台观察 | 10秒预算 |
| --- | --- | --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | --- |
| distributed | 24 | 1 | a-sql | 161.567 | 84.032 | 527.335 | 974.627 | 370.502 | 已排空（观察 53916.62ms，剩余 0） | 失败 |
| distributed | 24 | 1 | b-legacy | 218.033 | 69.272 | 299.455 | 836.247 | 243.306 | 无后台 | 不适用 |
| distributed | 24 | 1 | c-inherited | 361.567 | 40.917 | 183.734 | 372.373 | 156.842 | 无后台 | 不适用 |
| distributed | 24 | 1 | d-fused | 418.500 | 35.360 | 170.698 | 392.845 | 137.478 | 无后台 | 不适用 |
| distributed | 24 | 1 | a-query | 277.767 | 53.555 | 278.510 | 499.947 | 247.870 | 超时未排空（观察 60006.81ms，剩余 2841） | 失败 |
| distributed | 24 | 1 | e-query | 429.400 | 33.410 | 176.866 | 417.574 | 163.124 | 无后台 | 不适用 |
| distributed | 24 | 2 | e-query | 539.800 | 30.771 | 121.704 | 208.961 | 115.558 | 无后台 | 不适用 |
| distributed | 24 | 2 | a-query | 390.133 | 41.592 | 168.766 | 374.495 | 156.411 | 超时未排空（观察 60009.90ms，剩余 6318） | 失败 |
| distributed | 24 | 2 | d-fused | 419.967 | 36.849 | 151.275 | 376.640 | 118.826 | 无后台 | 不适用 |
| distributed | 24 | 2 | c-inherited | 359.300 | 38.637 | 189.640 | 503.536 | 145.693 | 无后台 | 不适用 |
| distributed | 24 | 2 | b-legacy | 168.167 | 62.683 | 522.974 | 1367.263 | 449.389 | 无后台 | 不适用 |
| distributed | 24 | 2 | a-sql | 253.567 | 59.232 | 346.883 | 550.671 | 218.067 | 超时未排空（观察 60023.44ms，剩余 3571） | 失败 |
| distributed | 24 | 3 | c-inherited | 333.733 | 40.906 | 219.985 | 522.381 | 165.957 | 无后台 | 不适用 |
| distributed | 24 | 3 | d-fused | 448.233 | 34.074 | 133.309 | 449.414 | 107.594 | 无后台 | 不适用 |
| distributed | 24 | 3 | a-query | 320.400 | 52.467 | 196.732 | 397.128 | 181.473 | 超时未排空（观察 60045.52ms，剩余 3941） | 失败 |
| distributed | 24 | 3 | e-query | 573.067 | 27.956 | 109.788 | 292.512 | 99.752 | 无后台 | 不适用 |
| distributed | 24 | 3 | a-sql | 466.167 | 34.401 | 143.855 | 325.919 | 108.732 | 超时未排空（观察 60012.49ms，剩余 8287） | 失败 |
| distributed | 24 | 3 | b-legacy | 439.167 | 36.516 | 147.879 | 342.321 | 128.592 | 无后台 | 不适用 |

后台观察从收齐任务、状态采样、原始证据落盘及积压查询之后开始。停写至排空精确时长未知，已观测排空时长及超时观察时长均为下界。超时预算失败；无后台不适用。

## 后台详细结果

| 轮次 | 组 | 前台尾部ms | 工具尾部ms | 观察ms | 排空ms（观察起点） | 结束积压 | 剩余积压 | 事件确认 | 作业校验 | 其他错误 |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| 1 | a-sql | 36.407 | 1815.539 | 53916.616 | 53916.616 | {'source_events': 4636, 'preview_targets': 16, 'pending_units': 4652} | {'source_events': 0, 'preview_targets': 0, 'pending_units': 0} | {'statuses': {'done': 4865}, 'all_acknowledged': True, 'changed_commands': 4865, 'confirmed_events': 4865} | {'status': 'passed'} | [] |
| 1 | a-query | 153.299 | 779.715 | 60006.806 | None | {'source_events': 7596, 'preview_targets': 58, 'pending_units': 7654} | {'source_events': 2813, 'preview_targets': 28, 'pending_units': 2841} | {'statuses': {'running': 4, 'waiting': 2764, 'done': 5589}, 'all_acknowledged': False, 'changed_commands': 8357, 'confirmed_events': 8357} | None | [] |
| 2 | a-query | 23.765 | 737.028 | 60009.901 | None | {'source_events': 10779, 'preview_targets': 58, 'pending_units': 10837} | {'source_events': 6295, 'preview_targets': 23, 'pending_units': 6318} | {'statuses': {'running': 5, 'waiting': 6226, 'done': 5490}, 'all_acknowledged': False, 'changed_commands': 11721, 'confirmed_events': 11721} | None | [] |
| 2 | a-sql | 97.006 | 954.837 | 60023.438 | None | {'source_events': 7261, 'preview_targets': 21, 'pending_units': 7282} | {'source_events': 3540, 'preview_targets': 31, 'pending_units': 3571} | {'statuses': {'running': 4, 'waiting': 3472, 'done': 4147}, 'all_acknowledged': False, 'changed_commands': 7623, 'confirmed_events': 7623} | None | [] |
| 3 | a-query | 37.780 | 600.310 | 60045.521 | None | {'source_events': 8779, 'preview_targets': 32, 'pending_units': 8811} | {'source_events': 3914, 'preview_targets': 27, 'pending_units': 3941} | {'statuses': {'running': 5, 'waiting': 3859, 'done': 5772}, 'all_acknowledged': False, 'changed_commands': 9636, 'confirmed_events': 9636} | None | [] |
| 3 | a-sql | 15.954 | 697.066 | 60012.494 | None | {'source_events': 13412, 'preview_targets': 47, 'pending_units': 13459} | {'source_events': 8256, 'preview_targets': 31, 'pending_units': 8287} | {'statuses': {'running': 4, 'waiting': 8190, 'done': 5807}, 'all_acknowledged': False, 'changed_commands': 14001, 'confirmed_events': 14001} | None | [] |

## 同轮比率

| 场景 | 并发 | 对照 | 轮次 | 吞吐比 | 总p95比 | 总p99比 | dispatch p95比 |
| --- | --- | --- | --- | ---: | ---: | ---: | ---: |
| distributed | 24 | b-legacy/a-sql | 1 | 1.349 | 0.568 | 0.858 | 0.657 |
| distributed | 24 | b-legacy/a-sql | 2 | 0.663 | 1.508 | 2.483 | 2.061 |
| distributed | 24 | b-legacy/a-sql | 3 | 0.942 | 1.028 | 1.050 | 1.183 |
| distributed | 24 | c-inherited/b-legacy | 1 | 1.658 | 0.614 | 0.445 | 0.645 |
| distributed | 24 | c-inherited/b-legacy | 2 | 2.137 | 0.363 | 0.368 | 0.324 |
| distributed | 24 | c-inherited/b-legacy | 3 | 0.760 | 1.488 | 1.526 | 1.291 |
| distributed | 24 | d-fused/c-inherited | 1 | 1.157 | 0.929 | 1.055 | 0.877 |
| distributed | 24 | d-fused/c-inherited | 2 | 1.169 | 0.798 | 0.748 | 0.816 |
| distributed | 24 | d-fused/c-inherited | 3 | 1.343 | 0.606 | 0.860 | 0.648 |
| distributed | 24 | d-fused/b-legacy | 1 | 1.919 | 0.570 | 0.470 | 0.565 |
| distributed | 24 | d-fused/b-legacy | 2 | 2.497 | 0.289 | 0.275 | 0.264 |
| distributed | 24 | d-fused/b-legacy | 3 | 1.021 | 0.901 | 1.313 | 0.837 |
| distributed | 24 | d-fused/a-sql | 1 | 2.590 | 0.324 | 0.403 | 0.371 |
| distributed | 24 | d-fused/a-sql | 2 | 1.656 | 0.436 | 0.684 | 0.545 |
| distributed | 24 | d-fused/a-sql | 3 | 0.962 | 0.927 | 1.379 | 0.990 |
| distributed | 24 | e-query/d-fused | 1 | 1.026 | 1.036 | 1.063 | 1.187 |
| distributed | 24 | e-query/d-fused | 2 | 1.285 | 0.805 | 0.555 | 0.972 |
| distributed | 24 | e-query/d-fused | 3 | 1.279 | 0.824 | 0.651 | 0.927 |
| distributed | 24 | a-query/a-sql | 1 | 1.719 | 0.528 | 0.513 | 0.669 |
| distributed | 24 | a-query/a-sql | 2 | 1.539 | 0.487 | 0.680 | 0.717 |
| distributed | 24 | a-query/a-sql | 3 | 0.687 | 1.368 | 1.218 | 1.669 |
| distributed | 24 | e-query/a-query | 1 | 1.546 | 0.635 | 0.835 | 0.658 |
| distributed | 24 | e-query/a-query | 2 | 1.384 | 0.721 | 0.558 | 0.739 |
| distributed | 24 | e-query/a-query | 3 | 1.789 | 0.558 | 0.737 | 0.550 |

## 三轮配对中位数及范围

| 对照 | 吞吐比 | 总p95比 | 总p99比 |
| --- | --- | --- | --- |
| b-legacy/a-sql | 0.942（0.663–1.349） | 1.028（0.568–1.508） | 1.050（0.858–2.483） |
| c-inherited/b-legacy | 1.658（0.760–2.137） | 0.614（0.363–1.488） | 0.445（0.368–1.526） |
| d-fused/c-inherited | 1.169（1.157–1.343） | 0.798（0.606–0.929） | 0.860（0.748–1.055） |
| d-fused/b-legacy | 1.919（1.021–2.497） | 0.570（0.289–0.901） | 0.470（0.275–1.313） |
| d-fused/a-sql | 1.656（0.962–2.590） | 0.436（0.324–0.927） | 0.684（0.403–1.379） |
| e-query/d-fused | 1.279（1.026–1.285） | 0.824（0.805–1.036） | 0.651（0.555–1.063） |
| a-query/a-sql | 1.539（0.687–1.719） | 0.528（0.487–1.368） | 0.680（0.513–1.218） |
| e-query/a-query | 1.546（1.384–1.789） | 0.635（0.558–0.721） | 0.737（0.558–0.835） |
