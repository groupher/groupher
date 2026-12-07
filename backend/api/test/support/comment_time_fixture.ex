defmodule GroupherServer.Test.CommentTimeFixture do
  @moduledoc "Sets UTC fixture times for comment ordering and article activity tests."

  import Ecto.Query

  alias GroupherServer.{CMS, Repo}
  alias CMS.Model.{Article, Comment, PinnedComment}

  def set_comment_order!(comments), do: set_order!(comments, Comment, :id)
  def set_pin_order!(comments), do: set_order!(comments, PinnedComment, :comment_id)

  def set_article_time!(article, timestamp) do
    query = from(a in Article, where: a.id == ^article.id)
    {1, _} = Repo.update_all(query, set: [inserted_at: timestamp, active_at: timestamp])
  end

  defp set_order!(comments, schema, key) do
    comments
    |> Enum.with_index()
    |> Enum.each(fn {comment, index} ->
      timestamp = DateTime.add(~U[2020-01-01 00:00:00Z], index, :second)
      query = from(row in schema, where: field(row, ^key) == ^comment.id)
      {1, _} = Repo.update_all(query, set: [inserted_at: timestamp])
    end)
  end
end
