defmodule GroupherServerWeb.Schema.CMS.Mutations.Operation do
  @moduledoc """
  GraphQL mutations for cross-entity CMS operations.

  This module covers operational actions like category binding, community
  subscription, tag indexing, and article move/mirror workflows.

  Business position:

      Client
        -> Absinthe schema / Operation
        -> resolver or domain context
        -> GraphQL response
  """

  use Helper.GqlSchemaSuite

  import GroupherServerWeb.Schema.Helper.Mutations
  alias GroupherServer.Passport
  alias Passport.GateAction, as: Action

  object :cms_operation_mutations do
    import_fields(:topic_mutations)
    @desc "Create a stable Article and its default mutable WorkingCopy"
    field :create_article, :article_working_copy do
      arg(:command_id, non_null(:id))
      arg(:community, non_null(:string))
      arg(:thread, non_null(:thread))
      arg(:title, :string)
      arg(:digest, :string)
      arg(:slug, :string)
      arg(:body_bag, :artiment_body_bag_input)
      arg(:tag_ids, list_of(:id))
      article_cover_args()
      article_thread_content_args()
      article_asset_args()

      middleware(M.Authorize, :login)
      middleware(M.BodyBagTrust, scope: "content:article:write")
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Articles.create_article/3)
    end

    @desc "Create and publish an Article atomically through one command and Receipt"
    field :create_and_publish_article, :article_public_snapshot do
      arg(:command_id, non_null(:id))
      arg(:community, non_null(:string))
      arg(:thread, non_null(:thread))
      arg(:title, :string)
      arg(:digest, :string)
      arg(:slug, :string)
      arg(:body_bag, non_null(:artiment_body_bag_input))
      arg(:tag_ids, list_of(:id))
      article_cover_args()
      article_thread_content_args()
      article_asset_args()

      middleware(M.Authorize, :login)
      middleware(M.BodyBagTrust, scope: "content:article:write")
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Articles.create_and_publish_article/3)
    end

    @desc "Save one Article WorkingCopy patch at its current revision"
    field :save_working_copy, :article_working_copy do
      arg(:item_edits, list_of(non_null(:widget_item_edit_input)))
      arg(:annotation_notes, list_of(non_null(:annotation_note_edit_input)))
      arg(:command_id, non_null(:id))
      arg(:article_id, non_null(:id))
      arg(:working_copy_id, non_null(:id))
      arg(:revision, non_null(:integer))
      arg(:community, non_null(:string))
      arg(:title, :string)
      arg(:digest, :string)
      arg(:slug, :string)
      arg(:body_bag, :artiment_body_bag_input)
      arg(:tag_ids, list_of(:id))
      article_cover_args()
      article_thread_content_args()
      article_asset_args()

      middleware(M.Authorize, :login)
      middleware(M.BodyBagTrust, scope: "content:article:write")
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Articles.save_working_copy/3)
    end

    @desc "Create an independent WorkingCopy from an immutable Article Snapshot"
    field :fork_snapshot, :article_working_copy_result do
      arg(:command_id, non_null(:id))
      arg(:snapshot_id, non_null(:id))
      arg(:community, non_null(:string))
      arg(:scope_type, non_null(:string))
      arg(:scope_id, non_null(:id))

      middleware(M.Authorize, :login)
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Articles.fork_snapshot/3)
    end

    @desc "Discard one editable WorkingCopy"
    field :delete_working_copy, :done_state do
      arg(:command_id, non_null(:id))
      arg(:article_id, non_null(:id))
      arg(:working_copy_id, non_null(:id))
      arg(:community, non_null(:string))

      middleware(M.Authorize, :login)
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Articles.delete_working_copy/3)
    end

    @desc "Select a saved Article Snapshot as the current public version"
    field :publish_article, :article_public_snapshot do
      arg(:command_id, non_null(:id))
      arg(:article_id, non_null(:id))
      arg(:community, non_null(:string))
      arg(:source, non_null(:article_working_copy_source_input))
      arg(:expected_public_snapshot_id, :id)

      middleware(M.Authorize, :login)
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Articles.publish_article/3)
    end

    @desc "Records one visible public Article read through ViewTracker"
    field :track_article_view, non_null(:article_view_track_result) do
      arg(:article, non_null(:article_path_input))

      middleware(M.ConditionalServiceScope,
        audience: "phoenix:view-api",
        scope: "view:track"
      )

      resolve(&R.CMS.ViewTracker.track_article_view/3)
    end

    @desc "Move one logical Article into Trash"
    field :trash_article, :trashed_article do
      arg(:command_id, non_null(:id))
      arg(:article, non_null(:article_path_input))

      middleware(M.Authorize, :login)
      middleware(M.FrontDesk, :article)
      resolve(&R.CMS.Articles.trash_article/3)
    end

    @desc "Restore one logical Article from Trash"
    field :restore_trashed_article, :article do
      arg(:command_id, non_null(:id))
      arg(:id, non_null(:id))
      arg(:community, non_null(:string))
      arg(:thread, non_null(:thread))

      middleware(M.Authorize, :login)
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Articles.restore_trashed_article/3)
    end

    @desc "Permanently delete one standalone Article aggregate from Trash"
    field :permanently_delete_trashed_article, :done_state do
      arg(:command_id, non_null(:id))
      arg(:id, non_null(:id))
      arg(:community, non_null(:string))
      arg(:thread, non_null(:thread))

      middleware(M.Authorize, :login)
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Articles.permanently_delete_trashed_article/3)
    end

    @desc "Permanently delete one complete Trash action"
    field :permanently_delete_trash_action, :done_state do
      arg(:command_id, non_null(:id))
      arg(:id, non_null(:id))
      arg(:community, non_null(:string))
      arg(:thread, non_null(:thread))

      middleware(M.Authorize, :login)
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Articles.permanently_delete_trash_action/3)
    end

    @desc "set category to a community"
    field :set_category, :community do
      arg(:command_id, non_null(:id))
      arg(:community, non_null(:string))
      arg(:category_id, non_null(:id))

      middleware(M.Authorize, :login)
      middleware(M.Passport, action: Action.category_set())
      middleware(M.FrontDesk, :community)

      resolve(&R.CMS.Communities.set_category/3)
    end

    @desc "unset category to a community"
    field :unset_category, :community do
      arg(:command_id, non_null(:id))
      arg(:community, non_null(:string))
      arg(:category_id, non_null(:id))

      middleware(M.Authorize, :login)
      middleware(M.Passport, action: Action.category_unset())
      middleware(M.FrontDesk, :community)

      resolve(&R.CMS.Communities.unset_category/3)
    end

    field :update_ticket_subscription, :community_subscription_update do
      arg(:community, non_null(:string))
      arg(:inner_id, non_null(:integer))
      arg(:scope_ref, non_null(:id))
      arg(:command_id, non_null(:id))
      arg(:action, non_null(:community_subscription_action))
      arg(:subscription_id, non_null(:id))
      arg(:revision, non_null(:integer))
      middleware(M.Authorize, :login)
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Communities.update_ticket_subscription/3)
    end

    field :update_post_subscription, :community_subscription_update do
      arg(:article, non_null(:article_path_input))
      arg(:option, non_null(:post_subscription_option))
      arg(:scope_ref, non_null(:id))
      arg(:command_id, non_null(:id))
      arg(:action, non_null(:community_subscription_action))
      arg(:subscription_id, non_null(:id))
      arg(:revision, non_null(:integer))
      middleware(M.Authorize, :login)
      middleware(M.FrontDesk, :article)
      resolve(&R.CMS.Communities.update_post_subscription/3)
    end

    @desc "本人选择、暂停、恢复或取消社区公开 Post 首发站内提醒。"
    field :update_community_subscription, :community_subscription_update do
      arg(:community, non_null(:string))
      arg(:command_id, non_null(:id))
      arg(:action, non_null(:community_subscription_action))
      arg(:subscription_id, non_null(:id))
      arg(:revision, non_null(:integer))
      middleware(M.Authorize, :login)
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Communities.update_community_subscription/3)
    end

    @desc "subscribe a community so it can appear in sidebar"
    field :subscribe_community, :community do
      arg(:command_id, non_null(:id))
      arg(:community, non_null(:string))

      middleware(M.Authorize, :login)
      middleware(M.FrontDesk, :community)

      resolve(&R.CMS.Communities.subscribe_community/3)
    end

    @desc "unsubscribe a community"
    field :unsubscribe_community, :community do
      arg(:command_id, non_null(:id))
      arg(:community, non_null(:string))

      middleware(M.Authorize, :login)
      middleware(M.FrontDesk, :community)

      resolve(&R.CMS.Communities.unsubscribe_community/3)
    end

    @desc "set a community_tag to content"
    field :set_community_tag, :article do
      arg(:command_id, non_null(:id))
      arg(:article, non_null(:article_path_input))
      arg(:community_tag_id, non_null(:id))

      middleware(M.Authorize, :login)
      middleware(M.Passport, action: Action.community_tag_set())
      middleware(M.FrontDesk, :article)

      resolve(&R.CMS.Communities.set_community_tag/3)
    end

    @desc "unset a tag to content"
    field :unset_community_tag, :article do
      arg(:command_id, non_null(:id))
      arg(:article, non_null(:article_path_input))
      arg(:community_tag_id, non_null(:id))

      middleware(M.Authorize, :login)
      middleware(M.Passport, action: Action.community_tag_unset())
      middleware(M.FrontDesk, :article)

      resolve(&R.CMS.Communities.unset_community_tag/3)
    end

    @desc "reindex tags in given group"
    field :reindex_tags_in_group, :done do
      arg(:command_id, non_null(:id))
      arg(:community, non_null(:string))
      arg(:thread, :thread, default_value: :post)
      arg(:group_id, non_null(:id))
      arg(:tags, list_of(:reindex_tag_input))

      middleware(M.Authorize, :login)
      middleware(M.Passport, action: Action.community_tag_reindex())

      resolve(&R.CMS.Communities.reindex_community_tags/3)
    end

    @desc "reindex tags across groups"
    field :reindex_community_tags, :done do
      arg(:command_id, non_null(:id))
      arg(:community, non_null(:string))
      arg(:thread, :thread, default_value: :post)
      arg(:tags, list_of(:reindex_community_tag_input))

      middleware(M.Authorize, :login)
      middleware(M.Passport, action: Action.community_tag_reindex())

      resolve(&R.CMS.Communities.reindex_community_tags_across_groups/3)
    end

    @desc "reindex tag groups"
    field :reindex_community_tag_groups, :done do
      arg(:command_id, non_null(:id))
      arg(:community, non_null(:string))
      arg(:thread, :thread, default_value: :post)
      arg(:groups, list_of(:reindex_community_tag_group_input))

      middleware(M.Authorize, :login)
      middleware(M.Passport, action: Action.community_tag_reindex())

      resolve(&R.CMS.Communities.reindex_community_tag_groups/3)
    end

    @desc "mirror article to other community"
    field :mirror_article, :article do
      arg(:command_id, non_null(:id))
      arg(:article, non_null(:article_path_input))
      arg(:target_community, non_null(:string))
      arg(:community_tags, list_of(:id), default_value: [])

      middleware(M.Authorize, :login)
      middleware(M.Passport, action: Action.article_mirror())
      middleware(M.FrontDesk, :target_community)
      middleware(M.FrontDesk, :article)

      resolve(&R.CMS.Articles.mirror_article/3)
    end

    @desc "unmirror article for community"
    field :unmirror_article, :article do
      arg(:command_id, non_null(:id))
      arg(:article, non_null(:article_path_input))
      arg(:target_community, non_null(:string))

      middleware(M.Authorize, :login)
      middleware(M.Passport, action: Action.article_unmirror())
      middleware(M.FrontDesk, :target_community)
      middleware(M.FrontDesk, :article)

      resolve(&R.CMS.Articles.unmirror_article/3)
    end

    @desc "move article to other community"
    field :move_article, :article do
      arg(:command_id, non_null(:id))
      arg(:article, non_null(:article_path_input))
      arg(:target_community, non_null(:string))
      arg(:community_tags, list_of(:id), default_value: [])

      middleware(M.Authorize, :login)
      middleware(M.Passport, action: Action.article_move())
      middleware(M.FrontDesk, :target_community)
      middleware(M.FrontDesk, :article)

      resolve(&R.CMS.Articles.move_article/3)
    end
  end
end
