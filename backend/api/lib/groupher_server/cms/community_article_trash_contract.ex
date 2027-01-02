# Generated from community-article-trash.json by packages/contracts/scripts/generate-community-article-trash-contract.mjs. Do not edit directly.
defmodule GroupherServer.CMS.CommunityArticleTrashContract do
  @moduledoc """
  Generated Community Article Trash thread values.

      JSON contract -> generated TS / Elixir values -> tests verify GraphQL and query contracts
  """

  @doc "Returns the supported thread atoms."
  def threads, do: [:post, :blog, :changelog, :doc]
end
