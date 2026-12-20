defmodule GroupherServer.Analysis.ArticleInsights.Query do
  @moduledoc """
  Reads Article business metrics from the hourly Analysis projection.

  This boundary authorizes the Article with CMS Gate and never scans raw metric
  events. ViewTracker owns visitor classification; Analysis owns the trend DTO.

      Article query -> Gate scope -> hourly projection -> trend DTO
  """

  import Ecto.Query

  alias GroupherServer.{Analysis, CMS, Repo}
  alias Analysis.{Const, MetricArchive, Model.ArticleHourlyMetric, Model.ArticleDailyMetric}
  alias Analysis.ArticleInsights.Calendar

  @snapshot_metrics [:upvotes_at_end, :emotion_at_end]

  @doc """
  返回有权读取的 UTC 周期统计；只在统计覆盖期内将缺失动作补零。

  ## Examples

      Analysis.ArticleInsights.trend(article, viewer, metrics: [:views])
  """
  @spec trend(map(), term(), keyword()) :: {:ok, map()} | {:error, term()}
  def trend(article, viewer, opts \\ [])

  def trend(%{id: _id} = article, viewer, opts) when is_list(opts) do
    with {:ok, article_type} <- CMS.article_insights_type(article),
         {:ok, _} <- CMS.authorize_article_insights(article, viewer, article_type, opts) do
      read_trend(article, article_type, opts)
    end
  end

  def trend(_article, _viewer, _opts), do: {:error, :invalid_article_insights_request}

  defp read_trend(article, article_type, opts) do
    with {:ok, metrics} <- requested_metrics(opts),
         {:ok, actor_types} <- requested_actor_types(opts),
         {:ok, is_authenticated} <- requested_authentication(opts),
         {:ok, range} <- Calendar.range(opts),
         {:ok, emotion} <- requested_emotion(opts, metrics),
         coverage = MetricArchive.coverage(),
         range = Map.put(range, :coverage_from, coverage.archive_from),
         {:ok, {snapshots, rows}} <-
           projection(
             article,
             article_type,
             range,
             metrics,
             actor_types,
             is_authenticated,
             emotion,
             opts
           ) do
      {:ok,
       build_result(
         range,
         metrics -- @snapshot_metrics,
         rows,
         snapshots,
         coverage,
         article,
         emotion
       )}
    end
  end

  defp projection(article, type, range, metrics, actors, auth, emotion, opts) do
    action_metrics = metrics -- @snapshot_metrics
    snapshot_metrics = Enum.filter(metrics, &(&1 in @snapshot_metrics))

    with {:ok, query} <-
           action_query(action_metrics, article, type, actors, auth, emotion, range, opts) do
      snapshots(article, type, range, snapshot_metrics, emotion, query)
    end
  end

  defp snapshots(article, :post, range, requested, emotion, query) do
    if :upvotes_at_end in requested do
      with {:ok, {upvotes, rows}} <-
             Analysis.InteractionSnapshots.read_series(article, range, query),
           {:ok, {rest, _}} <-
             snapshots_legacy(article, range, requested -- [:upvotes_at_end], emotion, nil) do
        {:ok, {Map.put(rest, :upvotes_at_end, upvotes), rows}}
      end
    else
      snapshots_legacy(article, range, requested, emotion, query)
    end
  end

  defp snapshots(article, _type, range, requested, emotion, query),
    do: snapshots_legacy(article, range, requested, emotion, query)

  defp snapshots_legacy(_article, _range, [], _emotion, query),
    do: {:ok, {%{}, if(query, do: Repo.all(query), else: [])}}

  defp snapshots_legacy(article, range, requested, emotion, query) do
    keys =
      Enum.map(requested, fn
        :upvotes_at_end -> "upvote"
        :emotion_at_end -> "emotion:" <> emotion
      end)

    with {:ok, {series, rows}} <-
           Analysis.HourlySnapshots.read_series(article, range, keys, query) do
      points =
        Map.new(Enum.zip(requested, keys), fn {metric, key} ->
          {metric, Map.fetch!(series, key)}
        end)

      {:ok, {points, rows}}
    end
  end

  defp action_query([], _, _, _, _, _, _, _), do: {:ok, nil}

  defp action_query(metrics, article, type, actors, auth, emotion, range, opts) do
    with {:ok, binding} <- resolve_binding(article, opts) do
      rows = fn schema ->
        action_rows(schema, binding, type, article.id, metrics, actors, auth, emotion, range)
      end

      hourly = rows.(ArticleHourlyMetric)

      selected =
        if range.interval == :hour do
          hourly
        else
          daily = rows.(ArticleDailyMetric)
          union_all(hourly, ^daily)
        end

      # 用数据库先合并周期与维度，读一年报表不把全年小时行送回应用。
      {:ok,
       from(r in subquery(selected),
         group_by: [
           r.bucket_started_at,
           r.metric,
           r.actor_type,
           r.is_authenticated,
           r.policy_version
         ],
         select: %{
           bucket_started_at: r.bucket_started_at,
           metric: r.metric,
           actor_type: r.actor_type,
           is_authenticated: r.is_authenticated,
           policy_version: r.policy_version,
           value: type(sum(r.value), :integer)
         }
       )}
    end
  end

  @doc """
  Resolves a public Article path through the Insights Gate scope and returns its trend.

  ## Examples

      Analysis.ArticleInsights.trend_by_path(%{community: "groupher", thread: :post, inner_id: 1}, viewer, [])
  """
  @spec trend_by_path(map(), term(), keyword()) :: {:ok, map()} | {:error, term()}
  def trend_by_path(article_path, viewer, opts \\ [])

  def trend_by_path(article_path, viewer, opts) when is_list(opts) do
    with {:ok, article} <- CMS.resolve_article_for_insights(article_path, viewer, opts),
         {:ok, article_type} <- CMS.article_insights_type(article) do
      community = Map.get(article_path, :community) || Map.get(article_path, "community")
      read_trend(article, article_type, Keyword.put(opts, :community, community))
    end
  end

  def trend_by_path(_article_path, _viewer, _opts) do
    {:error, :invalid_article_insights_request}
  end

  @doc """
  Normalizes the public Insights filter and derives viewer Passport scope.

  ## Examples

      Analysis.ArticleInsights.trend_by_public_filter(article_path, viewer, %{metrics: [:views]})
  """
  @spec trend_by_public_filter(map(), term(), map()) ::
          {:ok, map()} | {:error, term()}
  def trend_by_public_filter(article_path, viewer, filter) when is_map(filter) do
    with {:ok, granted_slugs} <- passport_granted_community_slugs(viewer) do
      opts =
        [
          from: Map.get(filter, :from),
          to: Map.get(filter, :to),
          metrics: Map.get(filter, :metrics),
          interval: Map.get(filter, :interval),
          emotion: Map.get(filter, :emotion),
          actor_types: Map.get(filter, :actor_types),
          is_authenticated: Map.get(filter, :is_authenticated),
          passport_granted_community_slugs: granted_slugs
        ]
        |> Enum.reject(fn {_key, value} -> is_nil(value) end)

      trend_by_path(article_path, viewer, opts)
    end
  end

  @doc """
  Returns the current closed metric vocabulary for Article Insights.

  ## Examples

      Analysis.ArticleInsights.metrics()
  """
  def metrics, do: @snapshot_metrics ++ Const.metrics()

  @doc "Returns the communities where the viewer has the Insights Passport grant."
  @spec passport_granted_community_slugs(term()) :: {:ok, [String.t()]} | {:error, term()}
  defdelegate passport_granted_community_slugs(viewer),
    to: CMS,
    as: :insights_granted_community_slugs

  defp requested_metrics(opts) do
    metrics = Keyword.get(opts, :metrics, Const.metrics())

    cond do
      not is_list(metrics) or not Enum.all?(metrics, &(&1 in metrics())) ->
        {:error, :invalid_insights_metric}

      :upvotes_at_end in metrics and not Analysis.Config.hourly_upvotes_enabled?() ->
        {:error, :article_hourly_upvotes_unavailable}

      true ->
        {:ok, Enum.uniq(metrics)}
    end
  end

  defp requested_actor_types(opts) do
    case Keyword.fetch(opts, :actor_types) do
      :error ->
        {:ok, nil}

      {:ok, nil} ->
        {:ok, nil}

      {:ok, kinds} when is_list(kinds) ->
        dimensions = GroupherServer.RequestActor.const_actor_types()

        if Enum.all?(kinds, &(&1 in dimensions)) do
          {:ok, Enum.uniq(kinds)}
        else
          {:error, :invalid_insights_actor_type}
        end

      _ ->
        {:error, :invalid_insights_actor_type}
    end
  end

  defp requested_authentication(opts) do
    case Keyword.fetch(opts, :is_authenticated) do
      :error -> {:ok, nil}
      {:ok, value} when is_boolean(value) -> {:ok, value}
      _ -> {:error, :invalid_insights_authentication_filter}
    end
  end

  defp requested_emotion(opts, metrics) do
    emotion =
      case opts[:emotion] do
        nil -> nil
        value when is_atom(value) or is_binary(value) -> to_string(value)
        _ -> :invalid
      end

    cond do
      is_nil(emotion) and :emotion_at_end in metrics ->
        {:error, :insights_emotion_required}

      is_nil(emotion) ->
        {:ok, nil}

      Enum.any?(CMS.list_configured_artiment_emotions(), &(to_string(&1) == emotion)) ->
        {:ok, emotion}

      true ->
        {:error, :invalid_insights_emotion}
    end
  end

  defp action_rows(
         schema,
         binding,
         article_type,
         article_id,
         metrics,
         actor_types,
         is_authenticated,
         emotion,
         range
       ) do
    interval = Atom.to_string(range.interval)

    query =
      from(row in schema,
        where:
          row.community_id == ^binding.community_id and row.binding_id == ^binding.id and
            row.article_type == ^article_type and row.article_id == ^article_id and
            row.bucket_started_at >= ^range.from and row.bucket_started_at < ^range.to and
            row.metric in ^metrics,
        select: %{
          bucket_started_at:
            type(fragment("date_trunc(?, ?)", ^interval, row.bucket_started_at), :utc_datetime),
          metric: row.metric,
          actor_type: row.actor_type,
          is_authenticated: row.is_authenticated,
          policy_version: row.policy_version,
          value: row.value
        }
      )

    view_filter = view_dimension_filter(actor_types, is_authenticated)
    metric_filter = dynamic([row], row.metric != ^:article_view or ^view_filter)
    query = from(row in query, where: ^metric_filter)

    if is_nil(emotion) do
      query
    else
      from(row in query,
        where: row.metric not in [:emotion_added, :emotion_removed] or row.emotion == ^emotion
      )
    end
  end

  defp view_dimension_filter(nil, nil), do: dynamic([row], true)

  defp view_dimension_filter(actor_types, is_authenticated) do
    actor_filter = actor_dimension_filter(actor_types)
    auth_filter = authentication_dimension_filter(is_authenticated)
    dynamic([row], ^actor_filter and ^auth_filter)
  end

  defp actor_dimension_filter(nil), do: dynamic([row], true)
  defp actor_dimension_filter(types), do: dynamic([row], row.actor_type in ^types)

  defp authentication_dimension_filter(nil), do: dynamic([row], true)

  defp authentication_dimension_filter(is_authenticated) do
    dynamic([row], row.is_authenticated == ^is_authenticated)
  end

  defp resolve_binding(article, opts) do
    requested_community = Keyword.get(opts, :community)

    with {:ok, bindings} <- CMS.articles_bindings_all(article) do
      matches =
        case requested_community do
          nil -> bindings
          ref -> Enum.filter(bindings, &community_matches?(&1.community, ref))
        end

      case matches do
        [%{id: binding_id, community_id: community_id} = binding]
        when is_integer(binding_id) and is_integer(community_id) ->
          {:ok, binding}

        _ ->
          {:error, :article_insights_community_required}
      end
    end
  end

  defp community_matches?(community, ref) do
    to_string(community.slug) == to_string(ref) or
      (not is_nil(community.aka) and to_string(community.aka) == to_string(ref))
  end

  defp build_result(range, metrics, rows, snapshots, coverage, article, emotion) do
    grouped =
      Enum.group_by(rows, &{&1.bucket_started_at, &1.metric})
      |> Map.new(fn {key, values} ->
        total = Enum.reduce(values, 0, &(&1.value + &2))
        versions = values |> Enum.map(& &1.policy_version) |> Enum.uniq() |> Enum.sort()
        {key, %{value: total, policy_versions: versions}}
      end)

    now = DateTime.utc_now(:second)

    retention_start =
      if range.interval == :hour do
        Helper.Datetime.shift(now, months: -Analysis.Config.hourly_metric_retention_months())
      else
        MetricArchive.cutoff(now)
      end

    coverage_start =
      if range.interval == :hour do
        retention_start
      else
        Enum.max_by([coverage.archive_from, retention_start], &DateTime.to_unix/1)
      end

    items =
      range
      |> Calendar.buckets()
      |> Enum.map(fn bucket ->
        ending = Calendar.shift(bucket, range.interval, 1)

        unavailable? =
          not DateTime.after?(ending, retention_start) or
            (DateTime.before?(bucket, coverage_start) and predates?(article, coverage_start))

        bucket_metrics =
          Map.new(metrics, fn metric ->
            typed? = not is_nil(emotion) and metric in [:emotion_added, :emotion_removed]

            missing_emotion? =
              (typed? && DateTime.before?(bucket, coverage.emotion_from)) and
                predates?(article, coverage.emotion_from)

            if unavailable? or missing_emotion? do
              {metric, %{value: nil, status: :unknown, policy_versions: []}}
            else
              {metric, Map.get(grouped, {bucket, metric}, %{value: 0, policy_versions: []})}
            end
          end)

        bucket_metrics =
          Enum.reduce(snapshots, bucket_metrics, fn {metric, points}, acc ->
            Map.put(acc, metric, Map.fetch!(points, bucket))
          end)

        %{
          bucket_started_at: bucket,
          bucket_ended_at: ending,
          metrics: bucket_metrics
        }
      end)

    policy_versions =
      rows
      |> Enum.map(& &1.policy_version)
      |> Enum.uniq()
      |> Enum.sort()

    %{
      interval: range.interval,
      from: range.from,
      to: range.to,
      items: items,
      policy_versions: policy_versions,
      has_mixed_policy: length(policy_versions) > 1
    }
  end

  defp predates?(%{inserted_at: %DateTime{} = created}, boundary) do
    DateTime.before?(created, boundary)
  end

  defp predates?(_article, _boundary), do: true
end
