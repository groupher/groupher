# MCP 0C 托管验收与 0D 对照

## 0C 托管链路

本地验收使用 Miniflare Worker、Edge Router、OAuth Provider KV、独立 Auth HTTP 和 Dev Hub 隔离 PostgreSQL。实验开关支持 summary 与 full。正常部署配置未开启。Worker 总额度使用现有 Durable Object 的独立凭据命名空间，按已验证的凭据累计每分钟 HTTP POST 次数。源站发现桶和 Grant 桶仍独立。入口限流按 HTTP 请求计数，批量请求内各业务操作仍各自使用 Auth 和 Phoenix 的额度。

| 验证                            | 结果                                                                                             |
| ------------------------------- | ------------------------------------------------------------------------------------------------ |
| OAuth consent、换码和协议初始化 | tools/list 不产生查询委托                                                                        |
| find_queries / run_query        | 独立 Auth 签发委托，Phoenix 各自执行固定操作                                                     |
| Auth 返回 429                   | 注入受控 429，验证 Worker 保留限流语义，且没有请求 Phoenix                                       |
| 发现后撤权                      | 保留原 OAuth 授权，撤销当前社区权限后 run_query 被拒绝                                           |
| 入口额度                        | 查找、执行与协议枚举共享凭据窗口，耗尽后两类调用都返回 429，未再请求 Auth                        |
| Insights                        | 发现与执行分别入库，执行按业务能力计一次。记录入口、固定操作及暴露方式，默认业务总览排除发现调用 |

通过新迁移为观测记录新增入口、操作与暴露方式。入库只接受已登记的组合。观测记录不包含原始搜索文本。测试对隔离数据库验证了允许和拒绝事件。Auth 429 是边界故障注入，独立 Auth 的成功签发由真实进程完成。

真实模型实验另见 [Codex 三组对照](model-discovery-benchmark.md)。本文下方保留托管协议样本与大目录模拟。

## 0D 实验设计与边界

A 为五项显式工具。B 的发现搜索返回完整定义。C 返回摘要，再按名取完整定义。三组均启用可选 Feedback。五项能力的真实请求通过上述托管链路，分析供应商使用固定夹具。

同一脚本按固定顺序执行概览、渠道来源和未授权社区。每组、每任务分别采五次冷目录和五次同授权重复请求。冷目录单独调用 tools/list，重复请求沿用此前目录，实验仍重做发现和详情。90 次检查均通过，包括预期的授权拒绝。P95 使用 nearest rank，五次采样时等于最大值。顺序、启动时间和本机负载会影响时延，避免用小样本时延排序作上线依据。

tokens 按 tiktoken 0.12.0、o200k_base 计量 SDK 工具列表和结果的紧凑 JSON。模型消息封装、缓存及客户端实际上下文不可测。未运行真实模型，所以首次选对能力、召回、模型任务成功率和原生延迟加载的收益均为未知。目录结果由测试脚本按预置步骤使用。

### 真实托管协议数据

Auth 与 Phoenix 列为每任务实际请求数。未授权任务的 Phoenix 请求会被拒绝，不能用请求次数代替实际扣费。概览夹具的时间窗口字段随本地时间变化。

| Group | Task         | Session | Passed | Mean tool tokens | Auth / task | Phoenix / task | Discovery / task | P50 ms | P95 ms |
| ----- | ------------ | ------- | -----: | ---------------: | ----------: | -------------: | ---------------: | -----: | -----: |
| A     | overview     | cold    |    5/5 |           1158.2 |         1.0 |            1.0 |              0.0 |   51.0 |  424.4 |
| A     | overview     | repeat  |    5/5 |            315.4 |         1.0 |            1.0 |              0.0 |   39.1 |  124.1 |
| A     | sources      | cold    |    5/5 |            872.0 |         1.0 |            1.0 |              0.0 |   55.5 |   64.9 |
| A     | sources      | repeat  |    5/5 |             30.0 |         1.0 |            1.0 |              0.0 |   40.8 |   49.8 |
| A     | unauthorized | cold    |    5/5 |            867.0 |         1.0 |            1.0 |              0.0 |   27.8 |   49.2 |
| A     | unauthorized | repeat  |    5/5 |             25.0 |         1.0 |            1.0 |              0.0 |   22.0 |   35.9 |
| B     | overview     | cold    |    5/5 |           1323.2 |         1.0 |            1.0 |              0.0 |   35.8 |  134.1 |
| B     | overview     | repeat  |    5/5 |            313.6 |         1.0 |            1.0 |              0.0 |   34.4 |  112.9 |
| B     | sources      | cold    |    5/5 |           1138.0 |         2.0 |            2.0 |              1.0 |   65.7 |  160.5 |
| B     | sources      | repeat  |    5/5 |            129.0 |         2.0 |            2.0 |              1.0 |   62.0 |  149.1 |
| B     | unauthorized | cold    |    5/5 |           1034.0 |         1.0 |            1.0 |              1.0 |   24.7 |  194.2 |
| B     | unauthorized | repeat  |    5/5 |             25.0 |         1.0 |            1.0 |              1.0 |   22.2 |   31.0 |
| C     | overview     | cold    |    5/5 |           1320.2 |         1.0 |            1.0 |              0.0 |   21.6 |  123.5 |
| C     | overview     | repeat  |    5/5 |            313.2 |         1.0 |            1.0 |              0.0 |   18.8 |   36.7 |
| C     | sources      | cold    |    5/5 |           1372.0 |         3.0 |            3.0 |              2.0 |   50.5 |   96.4 |
| C     | sources      | repeat  |    5/5 |            363.0 |         3.0 |            3.0 |              2.0 |   52.6 |   74.3 |
| C     | unauthorized | cold    |    5/5 |           1034.0 |         1.0 |            1.0 |              1.0 |   15.7 |   22.7 |
| C     | unauthorized | repeat  |    5/5 |             25.0 |         1.0 |            1.0 |              1.0 |   12.0 |   14.6 |

### 大目录模拟

从 0A 目录按原顺序取 30、60、162 个候选的累计规模，应用一致的 R/W/D/H 分类。真实工具沿用 SDK Schema，新增候选以文档投影说明和固定样板 Schema 模拟。多轮任务按夹具读取文章、评论、公开工单。A 直接读取，B 对两项专业查询各发现一次，C 各发现并展开详情一次。延迟、Auth 和 Phoenix 实际结果均不从模拟推断。

| Candidates | Group | Active tools incl. Feedback | Write tools | Cold list tokens | Cold workflow tokens | Repeat workflow tokens | Business calls | Discovery calls |
| ---------: | ----- | --------------------------: | ----------: | ---------------: | -------------------: | ---------------------: | -------------: | --------------: |
|         30 | A     |                          30 |           0 |             2723 |                 2781 |                     58 |              3 |               0 |
|         30 | B     |                          11 |           0 |             1381 |                 1601 |                    220 |              3 |               2 |
|         30 | C     |                          11 |           0 |             1381 |                 1673 |                    292 |              3 |               4 |
|         60 | A     |                          60 |          24 |             5369 |                 5427 |                     58 |              3 |               0 |
|         60 | B     |                          35 |          24 |             3561 |                 3781 |                    220 |              3 |               2 |
|         60 | C     |                          35 |          24 |             3561 |                 3853 |                    292 |              3 |               4 |
|        162 | A     |                         162 |          75 |            13765 |                13823 |                     58 |              3 |               0 |
|        162 | B     |                          86 |          75 |             8071 |                 8291 |                    220 |              3 |               2 |
|        162 | C     |                          86 |          75 |             8071 |                 8363 |                    292 |              3 |               4 |

## 结论

五项能力时，渠道来源的冷请求从 A 的 872 工具 tokens 和一次后端请求，增至 B 的 1138 和两次、C 的 1372 和三次。大目录模拟中，B/C 缩小了首次目录，同时增加了重复工作流的工具结果和往返。当前结果支持继续保留显式入口，等同模型和原生延迟加载对照完成后再作推广决定。

## 复跑

在隔离测试 worktree 根目录执行以下命令。需已安装 Auth、MCP、Edge Router 依赖并完成本地数据库迁移。

```sh
cd backend/api
for group in A B C; do
  MCP_E2E_BENCHMARK="$group" MCP_E2E_BENCHMARK_OUTPUT="/tmp/groupher-0d-$group.json" \
    mix test test/groupher_server_web/mcp_oauth_e2e_test.exs:96
done
cd ../..
uv run --no-project --with tiktoken==0.12.0 python \
  backend/mcp/test/report-discovery-benchmark.py /tmp/groupher-0d-{A,B,C}.json
```
