defmodule GroupherServer.CMS.SearchArtiments.Algolia do
  @moduledoc """
  Algolia implementation of the Search Artiments platform contract.

  Business position:

      Resolver / Oban
        -> CMS.SearchArtiments
        -> Algolia
        -> search platform
  """

  require Logger

  alias GroupherServer.CMS
  alias Helper.T

  alias CMS.{ErrorCat, SearchArtiments}
  alias SearchArtiments.{Artiment, Config, Query}

  @behaviour CMS.SearchArtiments.PlatformAdapter

  @ranked_result_window 1000
  @timeout 5_000
  @task_poll_interval 100
  @task_poll_attempts 50
  @default_max_plain_text_bytes 7_000

  @impl true
  @doc """
  Batches upserts artiment records into the Algolia index.

  An empty artiment list is a no-op. Submitted tasks are recorded before
  returning. Use `wait_for_task: true` to wait for publication.

  ## Examples

      Algolia.upsert([artiment], [])

  """
  def upsert([], _opts), do: {:ok, :pass}

  def upsert(artiments, opts) when is_list(artiments) do
    requests =
      Enum.map(artiments, fn artiment ->
        %{"action" => "addObject", "body" => platform_record(artiment)}
      end)

    admin_request(:upsert, :post, "/1/indexes/#{index_name()}/batch", %{"requests" => requests},
      expected_object_ids: length(requests),
      wait_for_task: Keyword.get(opts, :wait_for_task, false)
    )
  end

  @impl true
  @doc "Deletes search objects from the configured Algolia index; an empty list is a no-op."
  def delete(refs), do: delete(refs, [])

  @doc "执行删除，可等待已登记的平台任务完成。"
  def delete([], _opts), do: {:ok, :pass}

  def delete(refs, opts) when is_list(refs) do
    requests =
      Enum.map(refs, fn ref ->
        %{"action" => "deleteObject", "body" => %{"objectID" => ref}}
      end)

    admin_request(:delete, :post, "/1/indexes/#{index_name()}/batch", %{"requests" => requests},
      expected_object_ids: length(requests),
      wait_for_task: Keyword.get(opts, :wait_for_task, false)
    )
  end

  @impl true
  @doc "Partially updates ranking fields on existing Algolia objects without creating missing objects."
  def update_metrics(updates), do: update_metrics(updates, [])

  @doc "更新指标，可等待已登记的平台任务完成。"
  def update_metrics([], _opts), do: {:ok, :pass}

  def update_metrics(updates, opts) when is_list(updates) do
    requests =
      Enum.map(updates, fn {ref, metrics} ->
        %{
          "action" => "partialUpdateObjectNoCreate",
          "body" => metrics |> encode_metrics() |> Map.put("objectID", ref)
        }
      end)

    admin_request(:metrics, :post, "/1/indexes/#{index_name()}/batch", %{"requests" => requests},
      expected_object_ids: length(requests),
      wait_for_task: Keyword.get(opts, :wait_for_task, false)
    )
  end

  @impl true
  @doc "Runs a relevance-ranked query with canonical pagination and decoded highlight fragments."
  def search(%Query{sort: sort}) when sort != :relevance do
    {:error, ErrorCat.custom("Algolia sort replicas are not configured")}
  end

  def search(%Query{} = query) do
    binding = %{
      surface: "search.artiments",
      order: %{"sort" => "relevance"},
      fingerprint:
        Base.encode64(
          :crypto.hash(:sha256, :erlang.term_to_binary(Map.from_struct(%{query | pagi: nil})))
        )
    }

    Helper.ORM.Pagi.Window.run(
      query.pagi,
      binding,
      fn offset, size ->
        body = %{
          "query" => query.text,
          "offset" => offset,
          "length" => size,
          "filters" => filters(query),
          "attributesToHighlight" => highlight_fields(query),
          "highlightPreTag" => "<mark>",
          "highlightPostTag" => "</mark>"
        }

        with {:ok, response} <- search_request(:post, "/1/indexes/#{index_name()}/query", body),
             {:ok, entries} <- decode_hits(response["hits"] || []) do
          {:ok, %{entries: entries, total: response["nbHits"] || 0}}
        end
      end,
      max_entries: @ranked_result_window
    )
  end

  @doc "Applies the index settings required by Search Artiments."
  @spec configure_index() :: T.done()
  def configure_index do
    settings = %{
      "searchableAttributes" => ["unordered(title)", "unordered(plainText)"],
      "attributesForFaceting" => [
        "filterOnly(type)",
        "filterOnly(thread)",
        "filterOnly(communityRef)",
        "filterOnly(articleId)",
        "filterOnly(authorRef)",
        "filterOnly(locale)"
      ],
      "paginationLimitedTo" => @ranked_result_window,
      "customRanking" => [
        "desc(contentAuthorityWeight)",
        "desc(upvotesCount)",
        "desc(commentsCount)",
        "desc(repliesCount)"
      ]
    }

    admin_request(:settings, :put, "/1/indexes/#{index_name()}/settings", settings,
      wait_for_task: true
    )
  end

  @doc "只轮询原供应商已登记的任务。确认后关闭请求，不重新发送写入。"
  def reconcile_task(attempt) do
    with {:ok, identity} <- writer_identity(),
         {:ok, current} <- GroupherServer.Search.legacy_task(identity, attempt),
         {task_id, ""} <- Integer.parse(current.task_ref),
         {:ok, :pass} <- complete_task(current, task_id) do
      {:ok, :pass}
    else
      {:error, _} = error -> error
      _ -> {:error, :invalid_task_ref}
    end
  end

  defp decode_hits(hits) do
    Enum.reduce_while(hits, {:ok, []}, fn hit, {:ok, acc} ->
      case Artiment.from_platform_map(hit) do
        {:ok, artiment} ->
          entry = %{artiment: artiment, highlights: decode_highlights(hit["_highlightResult"])}
          {:cont, {:ok, [entry | acc]}}

        error ->
          {:halt, error}
      end
    end)
    |> case do
      {:ok, entries} -> {:ok, Enum.reverse(entries)}
      error -> error
    end
  end

  defp decode_highlights(nil), do: []

  defp decode_highlights(result) do
    [
      highlight(:title, result["title"]),
      highlight(:plain_text, result["plainText"])
    ]
    |> Enum.reject(&is_nil/1)
  end

  defp highlight(_field, nil), do: nil
  defp highlight(field, %{"value" => value}), do: %{field: field, fragments: [value]}
  defp highlight(_field, _), do: nil

  defp filters(query) do
    [
      equality("communityRef", query.scope[:community_ref]),
      equality("articleId", query.scope[:article_id]),
      any_of("type", Enum.map(Query.types(query), &encode_enum/1)),
      any_of("thread", Enum.map(Query.threads(query), &encode_enum/1)),
      any_of("authorRef", query.filters[:author_refs]),
      any_of("locale", query.filters[:locales])
    ]
    |> Enum.reject(&is_nil/1)
    |> Enum.join(" AND ")
  end

  defp equality(_field, nil), do: nil
  defp equality(field, value), do: ~s(#{field}:"#{escape_filter(value)}")

  defp any_of(_field, []), do: nil

  defp any_of(field, values) do
    values
    |> Enum.map_join(" OR ", &equality(field, &1))
    |> then(&"(#{&1})")
  end

  defp escape_filter(value) do
    value
    |> to_string()
    |> String.replace("\\", "\\\\")
    |> String.replace("\"", "\\\"")
  end

  defp encode_enum(value), do: value |> Atom.to_string() |> String.upcase()

  defp highlight_fields(%Query{highlight: true}), do: ["title", "plainText"]
  defp highlight_fields(_), do: []

  defp platform_record(%Artiment{} = artiment) do
    max_bytes = Keyword.get(config(), :max_plain_text_bytes, @default_max_plain_text_bytes)
    {plain_text, truncated?} = truncate_utf8(artiment.plain_text, max_bytes)

    artiment
    |> Map.put(:plain_text, plain_text)
    |> Map.put(:plain_text_truncated, truncated?)
    |> Artiment.to_platform_map()
    |> Map.put("contentAuthorityWeight", authority_weight(artiment))
  end

  defp authority_weight(%Artiment{thread: thread}) when thread in [:doc, :changelog], do: 3
  defp authority_weight(%Artiment{type: :article}), do: 2
  defp authority_weight(_), do: 1

  defp truncate_utf8(text, max_bytes) when byte_size(text) <= max_bytes, do: {text, false}

  defp truncate_utf8(text, max_bytes) do
    truncated =
      text
      |> String.graphemes()
      |> Enum.reduce_while({[], 0}, fn grapheme, {acc, size} ->
        next_size = size + byte_size(grapheme)

        if next_size > max_bytes do
          {:halt, {acc, size}}
        else
          {:cont, {[grapheme | acc], next_size}}
        end
      end)
      |> elem(0)
      |> Enum.reverse()
      |> IO.iodata_to_binary()

    {truncated, true}
  end

  defp admin_request(action, method, path, body, opts) do
    result =
      with {:ok, identity} <- writer_identity(),
           {:ok, attempt} <-
             GroupherServer.Search.begin_legacy_delivery(
               identity,
               action,
               {method, path, body}
             ),
           {:ok, response} <- request(method, path, body, :admin_api_key, false),
           {:ok, task_id} <- fetch_task_id(response),
           task_ref = Integer.to_string(task_id),
           {:ok, attempt} <- GroupherServer.Search.legacy_submitted(attempt, task_ref),
           {:ok, :pass} <- validate_object_ids(response, Keyword.get(opts, :expected_object_ids)) do
        if Keyword.get(opts, :wait_for_task, false) do
          complete_task(attempt, task_id)
        else
          {:ok, :pass}
        end
      end

    log_error(result, method, path)
    result
  end

  defp writer_identity do
    with {:ok, account} <- required_config(:application_id),
         {:ok, _} <- required_config(:admin_api_key),
         {:ok, index} <- required_config(:index_name) do
      {:ok, ["algolia", account, index]}
    end
  end

  defp complete_task(attempt, task_id) do
    with {:ok, :pass} <- wait_for_task(task_id, @task_poll_attempts),
         {:ok, _} <- GroupherServer.Search.legacy_confirmed(attempt, Integer.to_string(task_id)) do
      {:ok, :pass}
    end
  end

  defp validate_object_ids(_response, nil), do: {:ok, :pass}

  defp validate_object_ids(%{"objectIDs" => object_ids}, expected)
       when is_list(object_ids) and length(object_ids) == expected do
    {:ok, :pass}
  end

  defp validate_object_ids(response, expected) do
    {:error,
     ErrorCat.search_platform(%{
       message: "unexpected Algolia batch response",
       expected: expected,
       response: response
     })}
  end

  defp fetch_task_id(%{"taskID" => task_id}) when is_integer(task_id), do: {:ok, task_id}

  defp fetch_task_id(response) do
    {:error, ErrorCat.search_platform(%{message: "missing Algolia taskID", response: response})}
  end

  defp wait_for_task(_task_id, 0) do
    {:error, ErrorCat.search_platform("timed out waiting for Algolia indexing task")}
  end

  defp wait_for_task(task_id, attempts_left) do
    case request(
           :get,
           "/1/indexes/#{index_name()}/task/#{task_id}",
           nil,
           :admin_api_key,
           false
         ) do
      {:ok, %{"status" => "published"}} ->
        {:ok, :pass}

      {:ok, %{"status" => "notPublished"}} ->
        Process.sleep(@task_poll_interval)
        wait_for_task(task_id, attempts_left - 1)

      {:ok, response} ->
        {:error,
         ErrorCat.search_platform(%{message: "invalid Algolia task status", response: response})}

      error ->
        error
    end
  end

  defp search_request(method, path, body) do
    result = request(method, path, body, :search_api_key, true)
    log_error(result, method, path)
    result
  end

  defp request(method, path, body, key_name, distributed?) do
    with {:ok, application_id} <- required_config(:application_id),
         {:ok, api_key} <- required_config(key_name) do
      host =
        if distributed? do
          "https://#{application_id}-dsn.algolia.net"
        else
          "https://#{application_id}.algolia.net"
        end

      middleware =
        [
          {Tesla.Middleware.BaseUrl, host},
          {Tesla.Middleware.Headers,
           [
             {"x-algolia-application-id", application_id},
             {"x-algolia-api-key", api_key}
           ]},
          {Tesla.Middleware.Timeout, timeout: @timeout},
          {Tesla.Middleware.JSON, engine: Jason}
        ]

      method
      |> request_middleware(key_name, middleware)
      |> Tesla.client()
      |> Tesla.request(method: method, url: path, body: body)
      |> parse_response()
    end
  end

  defp request_middleware(method, :admin_api_key, middleware) when method != :get do
    middleware
  end

  defp request_middleware(_, _, middleware) do
    [{Tesla.Middleware.Retry, delay: 200, max_retries: 2} | middleware]
  end

  defp encode_metrics(metrics) do
    metrics
    |> Enum.reduce(%{}, fn
      {:upvotes_count, value}, acc ->
        Map.put(acc, "upvotesCount", value)

      {:comments_count, value}, acc ->
        Map.put(acc, "commentsCount", value)

      {:replies_count, value}, acc ->
        Map.put(acc, "repliesCount", value)

      {:updated_at, %DateTime{} = value}, acc ->
        Map.put(acc, "updatedAt", DateTime.to_iso8601(value))

      _, acc ->
        acc
    end)
  end

  defp log_error({:error, reason}, method, path) do
    Logger.warning("Search platform request failed",
      platform: :algolia,
      method: method,
      path: path,
      reason: inspect(reason)
    )
  end

  defp log_error(_result, _method, _path), do: :pass

  defp parse_response({:ok, %Tesla.Env{status: status, body: body}}) when status in 200..299 do
    if is_map(body) do
      {:ok, body}
    else
      {:error, ErrorCat.search_platform("empty Algolia response")}
    end
  end

  defp parse_response({:ok, %Tesla.Env{status: status, body: body}}) do
    {:error, ErrorCat.search_platform(%{status: status, body: body})}
  end

  defp parse_response({:error, reason}), do: {:error, ErrorCat.search_platform(reason)}

  defp required_config(key) do
    case Keyword.get(config(), key) do
      value when is_binary(value) and value != "" -> {:ok, value}
      _ -> {:error, ErrorCat.search_platform("missing Algolia #{key}")}
    end
  end

  defp index_name, do: Keyword.fetch!(config(), :index_name)

  defp config, do: Config.algolia()
end
