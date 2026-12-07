defmodule GroupherServer.CMS.Model.ArticleStats do
  @moduledoc """
  Stores view counts, comment summaries and their revisions for a stable Article.
  CMS.ArticleStats joins this row with interaction owners when serving public reads.

      ViewTracker / Comments.Summary -> cms.article_stats -> CMS.ArticleStats
  """

  use Ecto.Schema

  alias GroupherServer.CMS
  alias CMS.Artiment.Threads
  alias CMS.Model.Embeds
  alias Helper.Constant.DBPrefix

  @schema_prefix DBPrefix.cms()
  schema "article_stats" do
    field(:thread, Ecto.Enum, values: Threads.article_enums())
    field(:article_id, Ecto.UUID)
    field(:views, :integer, default: 0)
    field(:views_revision, :integer, default: 0)
    field(:comments_count, :integer, default: 0)
    field(:comments_participants_count, :integer, default: 0)
    field(:comments_revision, :integer, default: 1)
    embeds_many(:comments_participants, Embeds.User, on_replace: :delete)
    field(:snapshot_at, :utc_datetime)

    timestamps(type: :utc_datetime)
  end
end
