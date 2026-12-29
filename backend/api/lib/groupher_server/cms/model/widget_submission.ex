defmodule GroupherServer.CMS.Model.WidgetSubmission do
  @moduledoc """
  Creation provenance of a single Widget Post or Comment. The nullable install
  reference permits removing an installation without losing speech provenance.
  Environment details are for authorized administration only.

  Post 或 Comment -> WidgetSubmission -> 安装和提交来源
  """
  use Ecto.Schema

  alias GroupherServer.CMS
  alias CMS.Model.{Article, Comment, CommunityWidget}

  @schema_prefix "cms"
  schema "widget_submissions" do
    belongs_to(:widget, CommunityWidget)
    belongs_to(:article, Article, type: Ecto.UUID)
    belongs_to(:comment, Comment)
    field(:author_number, :integer)
    field(:origin, :string)
    field(:path, :string)
    field(:environment, :map)
    timestamps(type: :utc_datetime)
  end
end
