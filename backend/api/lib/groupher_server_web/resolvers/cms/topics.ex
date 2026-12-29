defmodule GroupherServerWeb.Resolvers.CMS.Topics do
  @moduledoc """
  只从当前登录身份和已解析社区构造话题命令。

      FrontDesk -> Subs -> 本人条件与原回执
  """
  alias GroupherServer.Subs

  def list(_, %{community: site}, %{context: %{cur_user: actor}}) do
    with {:ok, rows} <- Subs.current_topics(site, actor) do
      {:ok, Enum.map(rows, &present/1)}
    end
  end

  def update(_, %{community: site} = args, %{context: %{cur_user: actor}}) do
    with {:ok, subscription} <- identifier(args.subscription_id),
         {:ok, condition} <- identifier(args.condition_id),
         {:ok, query} <-
           definition(args.action, Map.get(args, :field), Map.get(args, :keyword), site.ref),
         request = %{
           action: args.action,
           subscription_id: subscription,
           revision: args.revision,
           condition_id: condition,
           query: query
         },
         {:ok, result} <- Subs.update_topic(site, actor, args.command_id, request) do
      {:ok,
       %{
         current: Enum.map(result.current, &present/1),
         receipt: %{
           subscription_id: result.receipt["subscription_id"],
           condition_id: result.receipt["condition_id"],
           revision: result.receipt["revision"]
         }
       }}
    end
  end

  defp identifier(value) when byte_size(value) in 1..19 do
    case Integer.parse(value) do
      {id, ""} when id in 0..9_223_372_036_854_775_807 -> {:ok, id}
      _ -> {:error, :invalid_subscription_request}
    end
  end

  defp identifier(_), do: {:error, :invalid_subscription_request}

  defp definition(:select, field, keyword, ref)
       when field in [:title, :full_text] and byte_size(keyword) in 1..256 do
    case String.trim(keyword) do
      "" ->
        {:error, :invalid_subscription_request}

      value ->
        query = %{"version" => 1, "communities" => [ref]}
        {:ok, Map.merge(query, source(field, value))}
    end
  end

  defp definition(action, nil, nil, _)
       when action in [:pause, :resume, :cancel, :enable_email, :disable_email] do
    {:ok, nil}
  end

  defp definition(_, _, _, _), do: {:error, :invalid_subscription_request}

  defp source(field, value) do
    scope = [
      %{"field" => "type", "op" => "eq", "value" => "article"},
      %{"field" => "thread", "op" => "eq", "value" => "post"}
    ]

    {text, filters} =
      case field do
        :title -> {"", scope ++ [%{"field" => "title", "op" => "contains", "value" => value}]}
        :full_text -> {value, scope}
      end

    %{"text" => text, "sources" => [%{"resource" => "artiment", "filter" => %{"and" => filters}}]}
  end

  defp present(row) do
    {field, keyword} = describe(row.topic_query)

    row
    |> Map.take([:subscription_id, :condition_id, :revision, :paused, :email_enabled])
    |> Map.merge(%{field: field, keyword: keyword})
  end

  defp describe(%{"text" => text, "sources" => [%{"filter" => %{"and" => filters}}]}) do
    scope = [
      %{"field" => "type", "op" => "eq", "value" => "article"},
      %{"field" => "thread", "op" => "eq", "value" => "post"}
    ]

    case {text, filters -- scope} do
      {value, []} when value != "" -> {:full_text, value}
      {"", [%{"field" => "title", "op" => "contains", "value" => value}]} -> {:title, value}
      _ -> {nil, nil}
    end
  end

  defp describe(_), do: {nil, nil}
end
