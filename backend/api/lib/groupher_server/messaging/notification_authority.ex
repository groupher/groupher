defmodule GroupherServer.Messaging.NotificationAuthority do
  @moduledoc """
  统一收件人修订与有界的社区依赖证明。普通授权核验只使用收件人修订。

      已核准事实 -> 按事实记录社区版本 -> 固定扫描或标读引用
  """

  @limit 128

  @doc "带社区版本证明的授权回调。"
  defguard scoped?(authorize) when is_function(authorize, 2)
  @doc "检查授权回调接受的参数形式。"
  defguard supported?(authorize) when is_function(authorize, 1) or scoped?(authorize)

  @doc "按核验器能力初始化扫描证明。"
  def initial(authorize) when scoped?(authorize), do: %{}
  def initial(_), do: nil

  @doc "完整核验一批事实及其依赖版本。"
  def capture(authorize, ids) when scoped?(authorize) do
    with {:ok, revision, %MapSet{} = visible, by_notice} when is_map(by_notice) <-
           authorize.(:facts, ids),
         true <- MapSet.new(Map.keys(by_notice)) == MapSet.new(ids),
         {:ok, _} <- merge_all(%{}, by_notice) do
      {:ok, revision, visible, by_notice}
    else
      _ -> {:error, :unavailable}
    end
  end

  def capture(authorize, ids) do
    with {:ok, revision, %MapSet{} = visible} <- authorize.(ids) do
      {:ok, revision, visible, %{}}
    end
  end

  @doc "复验已保存的社区版本。"
  def validate(authorize, proof) when scoped?(authorize) and is_map(proof) do
    if valid?(proof), do: authorize.(:versions, proof), else: {:error, :unavailable}
  end

  def validate(authorize, nil) when is_function(authorize, 1), do: {:ok, :current}
  def validate(_, _), do: {:error, :stale_scan}

  @doc "合并证明并拒绝冲突或超出依赖上限的版本。"
  def merge_all(nil, by_notice) when map_size(by_notice) == 0, do: {:ok, nil}

  def merge_all(proof, by_notice) when is_map(proof) do
    Enum.reduce_while(by_notice, {:ok, proof}, fn {_, versions}, {:ok, acc} ->
      if valid?(versions) and
           Enum.all?(versions, fn {id, version} -> acc[id] in [nil, version] end) do
        combined = Map.merge(acc, versions)
        if valid?(combined), do: {:cont, {:ok, combined}}, else: {:halt, {:error, :unavailable}}
      else
        {:halt, {:error, :unavailable}}
      end
    end)
  end

  defp valid?(proof) when is_map(proof) and map_size(proof) <= @limit do
    Enum.all?(proof, fn
      {id, version}
      when is_binary(id) and byte_size(id) <= 19 and is_integer(version) and version > 0 ->
        case Integer.parse(id) do
          {number, ""} ->
            number > 0 and number <= 9_223_372_036_854_775_807 and Integer.to_string(number) == id

          _ ->
            false
        end

      _ ->
        false
    end)
  end

  defp valid?(_), do: false
end
