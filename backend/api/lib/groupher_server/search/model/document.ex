defmodule GroupherServer.Search.Model.Document do
  @moduledoc """
  完整文档键和来源修订。撤回及终局记录清空搜索内容。

      CMS 已选版投影 -> 规范化文档 -> 修订比较和原子写入
  """

  use Ecto.Schema
  alias Helper.Constant.DBPrefix

  @schema_prefix DBPrefix.search()
  @primary_key false
  @max_id 9_223_372_036_854_775_807
  @key [:type, :thread, :resource_ref, :scope_ref]
  @identity [:article_id, :community_ref]
  @revisions [:article_revision, :binding_revision, :resource_revision]
  @content [:title, :plain_text, :snapshot_id, :body_version, :body_hash]
  @fields @key ++ @identity ++ @revisions ++ [:state] ++ @content

  schema "documents" do
    field(:type, Ecto.Enum, values: [:article, :comment], primary_key: true)
    field(:thread, Ecto.Enum, values: [:post, :blog, :changelog, :doc], primary_key: true)
    field(:resource_ref, :string, primary_key: true)
    field(:scope_ref, :integer, primary_key: true)
    field(:article_id, Ecto.UUID)
    field(:community_ref, :string)
    field(:article_revision, :integer)
    field(:binding_revision, :integer)
    field(:resource_revision, :integer)
    field(:state, Ecto.Enum, values: [:active, :withdrawn, :deleted])
    field(:title, :string)
    field(:plain_text, :string)
    field(:snapshot_id, Ecto.UUID)
    field(:body_version, :integer)
    field(:body_hash, :string)
    timestamps(type: :utc_datetime)
  end

  @doc "完整键的固定顺序。"
  def key_fields, do: @key

  @doc "批量更新只覆盖修订及派生内容。"
  def mutable_fields, do: @revisions ++ [:state, :updated_at] ++ @content

  @doc "保留空正文，拒绝缺少身份、修订或选版凭据的输入。"
  def prepare(input) when is_map(input) and not is_struct(input) do
    with true <- Map.keys(input) -- @fields == [],
         doc = struct!(__MODULE__, input),
         true <- valid_identity?(doc) and valid_revision?(doc) and valid_content?(doc) do
      doc = %{doc | title: normalize(doc.title), plain_text: normalize(doc.plain_text)}
      {:ok, Map.new(@fields, fn field -> {field, Map.fetch!(doc, field)} end)}
    else
      _ -> {:error, :invalid_document}
    end
  end

  def prepare(_), do: {:error, :invalid_document}

  defp normalize(nil), do: nil

  defp normalize(text) do
    text |> String.downcase(:ascii) |> String.split() |> Enum.join(" ")
  end

  defp valid_identity?(doc) do
    positive?(doc.scope_ref) and uuid?(doc.article_id) and text?(doc.community_ref) and
      String.trim(doc.community_ref) != "" and doc.thread in [:post, :blog, :changelog, :doc] and
      resource?(doc)
  end

  defp resource?(%{type: :article, resource_ref: ref, article_id: id}), do: ref == id

  defp resource?(%{type: :comment, resource_ref: ref})
       when is_binary(ref) and byte_size(ref) <= 19 do
    case Integer.parse(ref) do
      {id, ""} -> positive?(id) and Integer.to_string(id) == ref
      _ -> false
    end
  end

  defp resource?(_), do: false

  defp valid_revision?(doc) do
    Enum.all?(@revisions, &positive?(Map.fetch!(doc, &1))) and
      (doc.type != :article or doc.resource_revision == doc.article_revision)
  end

  defp valid_content?(%{state: state} = doc) when state in [:withdrawn, :deleted] do
    Enum.all?(@content, &is_nil(Map.fetch!(doc, &1)))
  end

  defp valid_content?(%{state: :active, type: :article} = doc) do
    text?(doc.title) and text?(doc.plain_text) and uuid?(doc.snapshot_id) and
      is_nil(doc.body_version) and is_nil(doc.body_hash)
  end

  defp valid_content?(%{state: :active, type: :comment} = doc) do
    is_nil(doc.title) and is_nil(doc.snapshot_id) and text?(doc.plain_text) and
      positive?(doc.body_version) and is_binary(doc.body_hash) and
      Regex.match?(~r/\A[0-9a-f]{64}\z/, doc.body_hash)
  end

  defp valid_content?(_), do: false

  defp positive?(value), do: is_integer(value) and value in 1..@max_id

  defp text?(value) do
    is_binary(value) and String.valid?(value) and not String.contains?(value, <<0>>)
  end

  defp uuid?(value) when is_binary(value) and byte_size(value) == 36 do
    Ecto.UUID.cast(value) == {:ok, value}
  end

  defp uuid?(_), do: false

  @doc "按逐维偏序比较，不拼接来自不同版本的内容。"
  def compare(current, incoming) do
    old = Map.take(current, @revisions)
    new = Map.take(incoming, @revisions)

    cond do
      Map.take(current, @identity) != Map.take(incoming, @identity) ->
        {:error, :identity_conflict}

      old == new and Map.take(current, @fields) == Map.take(incoming, @fields) ->
        {:ok, :unchanged}

      old == new ->
        {:error, :revision_conflict}

      current.state == :deleted and incoming.state != :deleted ->
        {:error, :terminal_deleted}

      Enum.all?(@revisions, &(new[&1] >= old[&1])) ->
        {:ok, :replace}

      Enum.all?(@revisions, &(new[&1] <= old[&1])) ->
        {:error, :stale_revision}

      true ->
        {:error, :refresh_required}
    end
  end
end
