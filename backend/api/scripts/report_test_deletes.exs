defmodule TestDeleteReport do
  @moduledoc """
  只报告能从调用处直接识别的整表删除，留给人工判断夹具归属。
  """

  def scan(path) do
    ast = path |> File.read!() |> Code.string_to_quoted!(file: path)

    {_, hits} =
      Macro.prewalk(ast, [], fn
        {:|>, _, [query, {{:., _, [repo, :delete_all]}, meta, opts}]} = node, hits ->
          {node, record(repo, meta, [query | opts], hits)}

        {{:., _, [repo, :delete_all]}, meta, args} = node, hits ->
          {node, record(repo, meta, args, hits)}

        node, hits ->
          {node, hits}
      end)

    Enum.reverse(hits)
  end

  defp record({:__aliases__, _, modules}, meta, [query | _], hits) do
    with :Repo <- List.last(modules),
         source when is_binary(source) <- source(query) do
      [{meta[:line], source} | hits]
    else
      _ -> hits
    end
  end

  defp record(_, _, _, hits), do: hits

  defp source({:__aliases__, _, _} = schema), do: Macro.to_string(schema)
  defp source(table) when is_binary(table), do: inspect(table)
  defp source({:from, _, args}) when is_list(args), do: from_source(args)

  defp source({{:., _, [{:__aliases__, _, [:Ecto, :Query]}, :from]}, _, args}) do
    from_source(args)
  end

  defp source(_), do: nil

  defp from_source([{:in, _, [_, schema]} | rest]), do: from_source([schema | rest])
  defp from_source([schema]), do: source(schema)

  defp from_source([schema, opts]) when is_list(opts) do
    if Keyword.keyword?(opts) and Keyword.keys(opts) -- [:prefix, :as] == [], do: source(schema)
  end

  defp from_source(_), do: nil
end

unless File.dir?("test") do
  raise "请从 backend/api 运行此报告"
end

hits =
  for path <- Path.wildcard("test/**/*.{ex,exs}"),
      {line, source} <- TestDeleteReport.scan(path) do
    IO.puts("#{path}:#{line}  #{source}")
  end

IO.puts("疑似无条件删除共 #{length(hits)} 处，仅报告。")
