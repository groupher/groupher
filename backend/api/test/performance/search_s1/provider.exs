defmodule SearchS1.Provider do
  @moduledoc """
  一万条同分文章的受控确认夹具。PG 负责召回，确认集合只在测试进程内生效。

      Search.run -> PG 键集续取 -> 进程内确认 -> 原序页面或预算错误
  """

  @behaviour GroupherServer.Search.Provider
  alias SearchS1.Engine

  @fields %{
    type: %{type: :enum, values: [:article], ops: [:eq], nullable: false},
    thread: %{type: :enum, values: [:post], ops: [:eq], nullable: false}
  }

  @impl true
  def search_resources do
    [
      %{
        resource: :artiment,
        fields: @fields,
        dimensions: [:type, :thread],
        index: true,
        engine: __MODULE__,
        default_sort: {:id, :asc},
        sorts: [id: :asc]
      }
    ]
  end

  @impl true
  def search_capabilities(_ctx) do
    scope = %{
      community: "a",
      selectors: %{type: :article, thread: :post},
      fields: %{type: [:eq], thread: [:eq]},
      sorts: [id: :asc]
    }

    {:ok, %{artiment: [scope]}}
  end

  @doc "固定语料的引擎版本。"
  def version, do: {:s1, 1}

  @doc "位置包含评分与完整键。只返回授权组合内的候选。"
  def fetch(
        %{text: text, scopes: [%{community: "a", selectors: %{type: :article, thread: :post}}]},
        _ctx,
        position,
        size
      ) do
    after_key = if is_nil(position), do: nil, else: List.to_tuple(position)
    rows = Engine.fetch(text, ["a"], after_key, size)

    candidates =
      for {_, type, thread, id, binding, revision} = row <- rows do
        %{key: {type, thread, id, binding}, revision: revision, position: Tuple.to_list(row)}
      end

    {:ok, %{candidates: candidates, exhausted: length(rows) < size}}
  end

  @impl true
  def search(_, _, candidates) when is_list(candidates) do
    allowed = Process.get({__MODULE__, :allowed})

    hits =
      for %{key: {_, _, id, _} = key} <- candidates, MapSet.member?(allowed, id), do: %{key: key}

    {:ok, Enum.reverse(hits)}
  end

  def search(_, _, _), do: {:error, :unsupported_query}

  @impl true
  def scan_keys(_, _), do: {:error, :unsupported_query}

  @impl true
  def documents(_, _), do: {:error, :unsupported_query}
end
