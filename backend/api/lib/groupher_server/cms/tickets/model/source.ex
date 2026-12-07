defmodule GroupherServer.CMS.Tickets.Model.Source do
  @moduledoc """
  Stores a typed source relation while keeping Ticket and source identities independent.

      User Ticket + source type/identity
        -> visibility-guarded relation
        -> source-specific projection and effects
  """

  use Ecto.Schema
  import Ecto.Changeset
  import Ecto.Query

  alias GroupherServer.CMS
  alias CMS.Model.Article
  alias Helper.Constant.DBPrefix

  @primary_key {:id, Ecto.UUID, autogenerate: true}
  @foreign_key_type Ecto.UUID
  @schema_prefix DBPrefix.cms()
  @types [:post, :blog, :changelog, :doc, :ticket, :comment]

  schema "ticket_sources" do
    belongs_to(:ticket, Article, type: Ecto.UUID)
    belongs_to(:post, Article, type: Ecto.UUID)
    belongs_to(:comment, CMS.Model.Comment, type: :integer)
    field(:type, Ecto.Enum, values: @types)
    timestamps(type: :utc_datetime)
  end

  def changeset(link, attrs) do
    link
    |> cast(attrs, [:ticket_id, :type, :post_id, :comment_id])
    |> validate_required([:ticket_id, :type])
    |> validate_target()
    |> validate_inclusion(:type, @types)
    |> foreign_key_constraint(:ticket_id)
    |> foreign_key_constraint(:post_id)
    |> foreign_key_constraint(:comment_id)
    |> unique_constraint([:ticket_id, :comment_id])
    |> check_constraint(:ticket_id, name: :ticket_sources_ticket_post_check)
    |> check_constraint(:type, name: :ticket_sources_type_check)
    |> check_constraint(:ticket_id, name: :ticket_source_requires_user_ticket)
    |> check_constraint(:post_id, name: :ticket_source_scope_guard)
    |> unique_constraint([:ticket_id, :post_id], name: :ticket_sources_ticket_post_index)
  end

  defp validate_target(changeset) do
    if get_field(changeset, :type) == :comment do
      validate_required(changeset, [:comment_id])
    else
      validate_required(changeset, [:post_id])
    end
  end

  def target_id(%__MODULE__{type: :comment, comment_id: id}), do: id
  def target_id(%__MODULE__{post_id: id}), do: id

  def target_attrs(:comment, id), do: %{type: :comment, comment_id: id}
  def target_attrs(type, id) when type in @types, do: %{type: type, post_id: id}

  def parse_target(type, id) do
    case Enum.find(@types, &(type in [&1, to_string(&1), String.upcase(to_string(&1))])) do
      nil ->
        {:error, :unsupported_ticket_source_type}

      :comment ->
        parse_comment(id)

      article_type ->
        case Ecto.UUID.cast(id) do
          {:ok, uuid} -> {:ok, {article_type, uuid}}
          :error -> {:error, CMS.Tickets.ErrorCat.invalid_ticket_content()}
        end
    end
  end

  defp parse_comment(id) when is_integer(id) and id > 0 and id <= 9_223_372_036_854_775_807 do
    {:ok, {:comment, id}}
  end

  defp parse_comment(id) when is_binary(id) do
    case Integer.parse(id) do
      {number, ""} -> parse_comment(number)
      _ -> {:error, CMS.Tickets.ErrorCat.invalid_ticket_content()}
    end
  end

  defp parse_comment(_id), do: {:error, CMS.Tickets.ErrorCat.invalid_ticket_content()}

  @doc "返回直接关联该文章以及关联该文章下评论的 Ticket 来源。"
  def for_parent(article_id) do
    comments = from(c in CMS.Model.Comment, where: c.article_id == ^article_id, select: c.id)
    from(s in __MODULE__, where: s.post_id == ^article_id or s.comment_id in subquery(comments))
  end

  def types, do: @types
end
