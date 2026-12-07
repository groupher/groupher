defmodule GroupherServer.CMS.Gate.Context.Access.PostComment do
  @moduledoc """
  Canonical Post and request binding admitted for one top-level Comment.

      Gate -> comment persistence, numbering and metric attribution
  """

  alias GroupherServer.CMS
  alias CMS.Model.{Article, ArticleBinding, Community}

  @type t :: %__MODULE__{
          article: Article.t(),
          community: Community.t(),
          binding: ArticleBinding.t(),
          question?: boolean()
        }

  @enforce_keys [:article, :community, :binding, :question?]
  defstruct @enforce_keys
end
