defmodule GroupherServerWeb.GraphQL.PublicInput do
  @moduledoc """
  公开参数 -> 资源路径、分页及命令校验。

  只处理凭据的受限视图。业务变更仍由 Changeset、Gate 和 Command 复核。
  SDK 提示从已编译的入参类型和同一组业务常量生成。
  """
  alias Absinthe.Type
  alias GroupherServer.{CMS, Passport}
  alias Passport.GateAction, as: Action
  alias GroupherServerWeb.GraphQL.PublicPagination

  @threads [:post, :blog, :changelog, :doc]
  @article_filters [:article_page_filter, :post_filter, :changelog_filter]
  @tag_limit 100
  @stats_limit 20
  @analysis_days 90
  @monitor_days 30
  @timeline_days 90
  @collection_limit 50

  @doc "按编译后参数类型选择具体业务校验，未声明限制的参数沿用 GraphQL 类型。"
  def valid?(field, args, entry) do
    Enum.all?(checks(field, entry), fn {name, {_hint, validate}} ->
      validate.(args, name)
    end) and valid_window?(args) and valid_command?(args, field)
  end

  @doc "仅输出 SDK 所需的限制提示，服务端不解释这些提示。"
  def sdk_hints(field, entry) do
    hints = Map.new(checks(field, entry), fn {key, {hint, _}} -> {key, hint} end)

    case field.args do
      %{from: _, until: _} ->
        Map.put(hints, :window, %{start: :from, stop: :until, days: @monitor_days})

      %{window_start: _, window_end: _} ->
        Map.put(hints, :window, %{start: :window_start, stop: :window_end, days: @timeline_days})

      %{priority: _, planned_start_at: _} ->
        Map.put(hints, :any, [:priority, :planned_start_at, :planned_end_at])

      _ ->
        hints
    end
  end

  defp checks(field, entry) do
    for {key, arg} <- field.args,
        check = check(key, Type.unwrap(arg.type), field, entry),
        do: {key, check}
  end

  defp check(:days, :integer, _, %{action: action}) do
    if action == Action.analysis_web_read(), do: integer(1, @analysis_days)
  end

  defp check(:inc_views, :boolean, _, %{action: action}) do
    if action == Action.community_read(), do: one_of([false])
  end

  defp check(:view, :doc_cover_view, _, _), do: one_of([:public])
  defp check(:visibility, :ticket_update_visibility_enum, _, _), do: one_of([:internal])

  defp check(:inner_id, :integer, _, %{action: action}) do
    if action == Action.ticket_read(), do: positive()
  end

  defp check(:ticket_number, :integer, _, %{action: action}) do
    if action == Action.ticket_feedback_read(), do: positive()
  end

  defp check(:inner_ids, :id, _, %{action: action}) do
    if action == Action.article_stats_read() do
      {%{min: 1, max: @stats_limit, item: %{local_id: true}},
       fn args, key ->
         ids = args[key]
         is_list(ids) and length(ids) in 1..@stats_limit and Enum.all?(ids, &local_id?/1)
       end}
    end
  end

  defp check(:article, :article_path_input, field, _) do
    threads = article_threads(field)
    {article_hint(threads), fn args, key -> article?(args[key], threads) end}
  end

  defp check(:comment, :comment_path_input, _, _) do
    {%{inner_id: %{local_id: true}, article: article_hint(@threads)},
     fn args, key ->
       case args[key] do
         %{article: path, inner_id: id} -> local_id?(id) and article?(path, @threads)
         _ -> false
       end
     end}
  end

  defp check(:thread, :thread, _, %{action: action}) do
    if action in [
         Action.article_stats_read(),
         Action.community_read(),
         Action.community_tag_stats_read()
       ] do
      one_of(@threads)
    end
  end

  defp check(:thread, type, field, _)
       when type in [:post_thread, :blog_thread, :doc_thread, :changelog_thread] do
    one_of([field.args.thread.default_value])
  end

  defp check(:slug, :string, _, %{action: action}) do
    if action == Action.community_tag_stats_read(), do: text(@tag_limit, false)
  end

  defp check(:filter, type, _, _) when type in @article_filters do
    allowed = [:community, :when, :order, :community_tag]

    {%{required: true, only: allowed, community_tag: %{min: 1, max: @tag_limit}},
     fn args, key ->
       filter = args[key]

       is_map(filter) and Map.keys(filter) -- allowed == [] and
         Enum.all?(filter, fn {key, value} ->
           not is_nil(value) and (key != :community_tag or text?(value, @tag_limit, false))
         end)
     end}
  end

  defp check(:filter, :ticket_filter, _, %{visibility: :internal}) do
    allowed = [:type, :status]

    {%{only: allowed},
     optional(fn filter ->
       is_map(filter) and Map.keys(filter) -- allowed == [] and
         Enum.all?(filter, fn {_, value} -> not is_nil(value) end)
     end)}
  end

  defp check(:filter, type, _, _) when type in [:ticket_filter, :comment_page_filter] do
    forbidden()
  end

  defp check(:pagi, :pagi_input, field, _) do
    article? = article_page?(field)
    {PublicPagination.hints(article?), optional(&PublicPagination.valid?(&1, article?))}
  end

  defp check(:query, :string, _, %{visibility: :internal, action: action}) do
    if action == Action.ticket_read_internal(), do: text(120, true)
  end

  defp check(:source, :feedback_source_input, _, _) do
    {%{source_ref: %{min: 1, max: 128}},
     optional(fn
       %{source_ref: value} -> text?(value, 128, false)
       _ -> false
     end)}
  end

  defp check(:source_path, :ticket_source_path_input, _, _) do
    {%{required: true, parent_number: %{min: 1}, comment_number: %{min: 1}},
     fn args, key ->
       source = args[key]

       is_map(source) and
         Enum.all?([:parent_number, :comment_number], fn number ->
           not Map.has_key?(source, number) or (is_integer(source[number]) and source[number] > 0)
         end)
     end}
  end

  defp check(:source_id, :id, %{args: %{source_path: _}}, _), do: forbidden()
  defp check(:expected_lifecycle_version, :integer, %{args: %{visibility: _}}, _), do: forbidden()

  defp check(key, :integer, _, %{effect: :write})
       when key in [:expected_workflow_version, :expected_lifecycle_version, :rank] do
    {%{min: 0}, optional(&(is_integer(&1) and &1 >= 0))}
  end

  defp check(:priority, :integer, _, %{effect: :write}), do: integer(0, 3)

  defp check(:body, :string, %{args: %{visibility: _}}, %{effect: :write}) do
    text(CMS.ticket_update_body_limit(), true)
  end

  defp check(:community, :string, %{args: %{post_id: _}}, %{effect: :write}), do: nil
  defp check(:community, :string, %{args: %{visibility: _}}, %{effect: :write}), do: nil
  defp check(:community, :string, _, %{effect: :write}), do: text(128, true)

  defp check(:assignee_logins, :string, _, %{effect: :write}) do
    collection(text_hint(100, true), &text?(&1, 100, true))
  end

  defp check(:tag_ids, :integer, _, %{effect: :write}) do
    collection(%{min: 1}, &(is_integer(&1) and &1 > 0))
  end

  defp check(:facets, _, _, %{effect: :write}) do
    collection(%{key: text_hint(100, true), value: text_hint(200, true)}, fn
      %{key: key, value: value} -> text?(key, 100, true) and text?(value, 200, true)
      _ -> false
    end)
  end

  defp check(key, :datetime, _, %{effect: :write})
       when key in [:planned_start_at, :planned_end_at] do
    {%{nullable: true}, fn _, _ -> true end}
  end

  defp check(key, :string, %{args: %{title: _, digest: _}}, %{effect: :write})
       when key in [:title, :digest] do
    {%{max: CMS.ticket_creation_limits()[key][:max]}, optional(&is_binary/1)}
  end

  defp check(_, _, _, _), do: nil

  defp optional(validate) do
    fn args, key -> not Map.has_key?(args, key) or validate.(args[key]) end
  end

  defp forbidden, do: {%{forbidden: true}, fn args, key -> not Map.has_key?(args, key) end}
  defp one_of(values), do: {%{only: values}, optional(&(&1 in values))}
  defp positive, do: {%{min: 1}, optional(&(is_integer(&1) and &1 > 0))}
  defp integer(min, max), do: {%{min: min, max: max}, optional(&(&1 in min..max))}
  defp text(max, nonblank), do: {text_hint(max, nonblank), optional(&text?(&1, max, nonblank))}
  defp text_hint(max, true), do: %{min: 1, max: max, nonblank: true}
  defp text_hint(max, false), do: %{min: 1, max: max}

  defp collection(item, valid?) do
    {%{max: @collection_limit, item: item},
     optional(fn values ->
       is_list(values) and length(values) <= @collection_limit and Enum.all?(values, valid?)
     end)}
  end

  defp valid_command?(args, %{args: %{priority: _, planned_start_at: _}}) do
    Enum.any?([:priority, :planned_start_at, :planned_end_at], &Map.has_key?(args, &1))
  end

  defp valid_command?(args, %{args: %{title: _, digest: _, command_id: _}}) do
    match?({:ok, _}, CMS.validate_ticket_creation(Map.take(args, [:title, :digest])))
  end

  defp valid_command?(_, _), do: true

  defp valid_window?(%{from: from, until: until}), do: window?(from, until, @monitor_days)

  defp valid_window?(%{window_start: from, window_end: until}) do
    window?(from, until, @timeline_days)
  end

  defp valid_window?(_), do: true

  defp window?(from, until, days) do
    DateTime.diff(until, from, :microsecond) in 1..(days * 86_400_000_000)
  end

  defp local_id?(id), do: is_binary(id) and Regex.match?(~r/^[1-9][0-9]{0,9}$/, id)

  defp text?(value, max, nonblank) do
    is_binary(value) and byte_size(value) in 1..max and
      (not nonblank or String.trim(value) != "")
  end

  defp article_threads(field) do
    type = Type.unwrap(field.type)
    if type in @threads, do: [type], else: @threads
  end

  defp article_hint(threads), do: %{inner_id: %{local_id: true}, thread: %{only: threads}}
  defp article?(%{inner_id: id, thread: thread}, threads), do: local_id?(id) and thread in threads
  defp article?(_, _), do: false

  defp article_page?(field) do
    Map.has_key?(field.args, :article) or Map.has_key?(field.args, :comment) or
      (Map.has_key?(field.args, :filter) and
         Type.unwrap(field.args.filter.type) in @article_filters)
  end
end
