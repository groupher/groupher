defmodule GroupherServer.CMS.SearchArtiments.Excerpts do
  @moduledoc """
  从 CMS 已确认的公开正文生成有界摘要和纯文本高亮。

      已授权标题与正文 -> 字面匹配 -> 摘要与文本段
  """

  @source_size 7_000
  @digest_size 180
  @leading_context 40

  @doc "限制确认 SQL 回读的当前正文字符数。"
  def source_size, do: @source_size

  @doc "构建字面查询词的匹配式，查询输入不会成为正则语法。"
  def pattern(text) do
    case String.split(text) do
      [] ->
        nil

      terms ->
        terms
        |> Enum.uniq()
        |> Enum.sort_by(&byte_size/1, :desc)
        |> Enum.map_join("|", &Regex.escape/1)
        |> Regex.compile!("iu")
    end
  end

  @doc "生成普通文本摘要和按匹配状态切分的高亮段。"
  def build(pattern, title, body) do
    digest = body |> context(pattern) |> String.slice(0, @digest_size)

    highlights =
      for {field, text} <- [title: title, plain_text: digest],
          not is_nil(pattern) and Regex.match?(pattern, text) do
        segments =
          for part <- Regex.split(pattern, text, include_captures: true, trim: true) do
            %{text: part, matched: Regex.match?(pattern, part)}
          end

        %{field: field, segments: segments}
      end

    %{digest: digest, highlights: highlights}
  end

  defp context(body, nil), do: body

  defp context(body, pattern) do
    case Regex.run(pattern, body, return: :index) do
      [{start, _}] ->
        prefix = binary_part(body, 0, start)

        lead =
          String.slice(prefix, max(String.length(prefix) - @leading_context, 0), @leading_context)

        lead <> binary_part(body, start, byte_size(body) - start)

      nil ->
        body
    end
  end
end
