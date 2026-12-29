defmodule GroupherServer.Messaging.NotificationAuthority do
  @moduledoc """
  统一收件人修订与有界的社区依赖证明。普通授权核验只使用收件人修订。

      已核准事实 -> 按事实记录社区版本 -> 固定扫描或标读引用
  """

  @limit 128
  @binding_limit 500
  @private_limit 128
  @article_limit 500
  @reference_limit 500
  @deadline "request_expires_at"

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
    with true <- valid?(proof) do
      {deadline, versions} = Map.pop(proof, @deadline)

      if is_nil(deadline) or deadline > DateTime.to_unix(DateTime.utc_now(), :microsecond) do
        authorize.(:versions, versions)
      else
        {:error, :stale_scan}
      end
    else
      _ -> {:error, :unavailable}
    end
  end

  def validate(authorize, nil) when is_function(authorize, 1), do: {:ok, :current}
  def validate(_, _), do: {:error, :stale_scan}

  @doc "合并证明并拒绝冲突或超出依赖上限的版本。"
  def merge_all(nil, by_notice) when map_size(by_notice) == 0, do: {:ok, nil}

  def merge_all(proof, by_notice) when is_map(proof) do
    Enum.reduce_while(by_notice, {:ok, proof}, fn {_, versions}, {:ok, acc} ->
      if valid?(versions) and
           Enum.all?(versions, fn {id, version} ->
             id == @deadline or acc[id] in [nil, version]
           end) do
        combined =
          Map.merge(acc, versions, fn
            @deadline, first, second -> min(first, second)
            _, version, _ -> version
          end)

        if valid?(combined), do: {:cont, {:ok, combined}}, else: {:halt, {:error, :unavailable}}
      else
        {:halt, {:error, :unavailable}}
      end
    end)
  end

  defp valid?(proof)
       when is_map(proof) and
              map_size(proof) <=
                @limit + @binding_limit + @private_limit + @article_limit + @reference_limit +
                  @binding_limit + 1 do
    bindings = Enum.count(proof, fn {key, _} -> match?("binding:" <> _, key) end)
    private = Enum.count(proof, fn {key, _} -> match?("private:" <> _, key) end)
    articles = Enum.count(proof, fn {key, _} -> match?("article:" <> _, key) end)
    references = Enum.count(proof, fn {key, _} -> match?("reference:" <> _, key) end)
    tags = Enum.count(proof, fn {key, _} -> match?("tag:" <> _, key) end)
    deadlines = if Map.has_key?(proof, @deadline), do: 1, else: 0

    bindings <= @binding_limit and private <= @private_limit and articles <= @article_limit and
      references <= @reference_limit and tags <= @binding_limit and
      map_size(proof) - bindings - private - articles - deadlines - references - tags <= @limit and
      Enum.all?(proof, &valid_dependency?/1)
  end

  defp valid?(_), do: false

  defp valid_dependency?(dependency) do
    case dependency do
      {@deadline, value} ->
        is_integer(value) and value > 0

      {"tag:" <> id, revision} when is_integer(revision) and revision >= 0 ->
        valid_id?(id)

      {"reference:" <> id, state} when state in [1, 2] ->
        Ecto.UUID.cast(id) == {:ok, id}

      {"article:" <> id, version} when is_integer(version) and version > 0 ->
        Ecto.UUID.cast(id) == {:ok, id}

      {"private:" <> id, version} when is_integer(version) and version > 0 ->
        valid_id?(id)

      {"binding:" <> id, state} when state in [1, 2] ->
        valid_id?(id)

      {id, version}
      when is_binary(id) and is_integer(version) and version > 0 ->
        valid_id?(id)

      _ ->
        false
    end
  end

  defp valid_id?(id) when byte_size(id) <= 19 do
    case Integer.parse(id) do
      {number, ""} ->
        number > 0 and number <= 9_223_372_036_854_775_807 and Integer.to_string(number) == id

      _ ->
        false
    end
  end

  defp valid_id?(_), do: false
end
