defmodule GroupherServerWeb.Schema.Helper.Objects do
  @moduledoc """
  Reusable Absinthe object macros for paged and cross-thread CMS results.

  Business position:

      Client
        -> Absinthe schema / Objects
        -> resolver or domain context
        -> GraphQL response
  """
  alias GroupherServer.CMS

  @threads CMS.list_configured_artiment_threads()

  @doc "Declares the resource-owned ArticleLite and Page contracts for every Article thread."
  defmacro article_page_objects do
    Enum.map(@threads, fn thread ->
      thread_field =
        if thread == :post do
          quote do
            field(:author, :common_user,
              resolve: &GroupherServerWeb.Resolvers.Widgets.article_account/3
            )

            field(:public_author, :public_author,
              resolve: &GroupherServerWeb.Resolvers.Widgets.article_public_author/3
            )

            @desc "Creation source of the post."
            field(:source, :string, resolve: &GroupherServerWeb.Resolvers.Widgets.post_source/3)
            @desc "Installation hostname at posting time."
            field(:widget_site, :string,
              resolve: &GroupherServerWeb.Resolvers.Widgets.post_site/3
            )
          end
        else
          quote do
            field(:author, non_null(:common_user))
            @desc "Workflow status of the article."
            field(:status, :article_status_enum)
          end
        end

      quote do
        object unquote(:"#{thread}_lite") do
          meta(:restricted, true)
          @desc "Stable article ID, shared across community listings."
          field(:id, non_null(:id), meta: [visibility: :public])
          @desc "Content thread this article belongs to."
          field(:thread, non_null(unquote(:"#{thread}_thread")), meta: [visibility: :public])
          @desc "Article ID within the listed community and thread."
          field(:inner_id, non_null(:id), meta: [visibility: :public])
          @desc "Published article title."
          field(:title, non_null(:string), meta: [visibility: :public])
          @desc "Short preview of the article body."
          field(:digest, :string, meta: [visibility: :public])
          @desc "Bounded upvote member preview for this list entry."
          field(:meta, non_null(:article_lite_meta),
            resolve: &GroupherServerWeb.Resolvers.CMS.Interactions.article_lite_preview_meta/3
          )

          @desc "Community for this listing."
          field(:community, non_null(:community))
          @desc "Tags for this article in the listed community."
          field(:community_tags, non_null(list_of(non_null(:community_tag))))
          @desc "Timestamp used to order the article by activity."
          field(:active_at, :datetime)
          @desc "Publication timestamp shown in this listing."
          field(:inserted_at, non_null(:datetime))
          @desc "Category assigned to the article, when applicable."
          field(:cat, :article_cat_enum)
          unquote(thread_field)
          @desc "Whether the article is pinned in this community."
          field(:is_pinned, non_null(:boolean))
        end

        object unquote(:"#{thread}_page") do
          meta(:restricted, true)
          @desc "Article summaries in the requested page."
          field(:entries, non_null(list_of(non_null(unquote(:"#{thread}_lite")))),
            meta: [visibility: :public]
          )

          @desc "Pinned article summaries returned separately from the page entries."
          field(:pinned_entries, non_null(list_of(non_null(unquote(:"#{thread}_lite")))))
          @desc "Pagination metadata for the requested page."
          field(:page_info, non_null(:page_info), meta: [visibility: :public])
        end
      end
    end)
  end
end
