defmodule GroupherServer.Search do
  @moduledoc """
  检索入口的查询准备。分页配置由可信产品入口决定。

      产品入口 -> Search.prepare_pagination -> Pagi -> 领域查询或索引候选
  """

  alias __MODULE__.{
    Direct,
    Documents,
    Execution,
    IndexOwnership,
    Match,
    OwnedArtiments,
    Pagination,
    Query,
    Registry
  }

  @doc "在领域已授权、已选列的查询上执行直接检索。"
  defdelegate direct(base, branch, ctx, paging, spec), to: Direct, as: :run

  @doc "在领域授权查询上应用显式结构条件，沿用检索限制和时间锚点。"
  defdelegate filter_authorized(query, tree, fields, ctx), to: Direct, as: :filter

  @doc "返回领域授权查询上的各个条件真值。"
  defdelegate project_conditions(query, conditions, fields, ctx), to: Direct

  @doc "验证并规范化本人可用的单社区直接匹配条件。"
  defdelegate validate_topic(input, community, recipient), to: Match

  @doc "按指定公开版本和可信订阅者上下文匹配同一资源。"
  defdelegate match(resource_ref, query, ctx), to: Match

  @doc "有界评估同一资源版本的候选，按独立候选键返回结果。"
  defdelegate batch_match(resource_ref, candidates, ctx), to: Match

  @doc "按资源和持久化字段名核对直接匹配资格，只有显式永久下线可终止旧条件。"
  defdelegate match_field_status(resource, field), to: Match, as: :field_status

  @doc "在旧代查询前后核对写权。"
  defdelegate legacy_read(read), to: IndexOwnership

  @doc "持有索引写权共享锁时登记旧工作，冻结期跳过登记。"
  defdelegate legacy_intent(register), to: IndexOwnership

  @doc "持久登记初始旧索引的外部请求。"
  defdelegate begin_legacy_delivery(identity, action, request), to: IndexOwnership

  @doc "记录旧索引的原始任务号。"
  defdelegate legacy_submitted(attempt, task_ref), to: IndexOwnership

  @doc "记录已完成的同步适配器回执。"
  defdelegate legacy_sync_completed(identity, attempt), to: IndexOwnership

  @doc "关闭已确认完成的旧索引请求。"
  defdelegate legacy_confirmed(attempt, task_ref), to: IndexOwnership

  @doc "读取等待原供应商确认的旧索引任务。"
  defdelegate legacy_task(identity, attempt), to: IndexOwnership

  @doc "写入已核对来源的索引文档，供内部投影使用。"
  defdelegate persist_documents(inputs), to: Documents, as: :persist

  @doc "启动时校验领域声明，构造可信上下文使用的注册表。"
  defdelegate registry(providers), to: Registry, as: :build

  @doc "载入版本化查询定义。"
  defdelegate decode(input), to: Query

  @doc "只保存规范化定义。"
  defdelegate encode(query), to: Query

  @doc "发现当前身份允许的资源和组合。"
  defdelegate capabilities(ctx), to: Execution

  @doc "以服务端授权上下文查询已接管文章索引。"
  defdelegate run_owned_articles(input, ctx, pagi), to: OwnedArtiments, as: :run

  @doc "以服务端授权上下文查询已接管索引中的单类全文结果。"
  defdelegate run_owned_artiments(input, ctx, pagi), to: OwnedArtiments, as: :run

  @doc "以服务端授权上下文查询已接管文章索引的建议。"
  defdelegate suggest_owned_articles(input, ctx), to: OwnedArtiments, as: :suggest_public

  @doc "执行单来源检索。"
  defdelegate run(query, ctx, pagi), to: Execution

  @doc "执行多来源建议。"
  defdelegate suggest(query, ctx), to: Execution

  @doc "按可信入口解析分页输入，索引全文在读取候选前完成 Cursor 校验。"
  defdelegate prepare_pagination(entry, input), to: Pagination, as: :prepare
end
