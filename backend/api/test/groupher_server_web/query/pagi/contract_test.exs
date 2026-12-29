defmodule GroupherServerWeb.PagiContractTest do
  use ExUnit.Case, async: true
  alias GroupherServerWeb.Schema

  @pages ~w(community_admin_directory_page community_admin_page user_page community_page collect_folder_page article_collection_page comment_collection_page post_page blog_page changelog_page doc_page community_asset_page article_asset_ref_page trash_page article_log_page community_activity_page community_application_page community_application_event_page search_artiment_page community_article_trash_page browser_session_page)a

  test "every paginated resource exposes entries and the single PageInfo union" do
    for name <- @pages do
      type = Absinthe.Schema.lookup_type(Schema, name)
      assert type, "missing canonical page #{name}"
      assert Map.has_key?(type.fields, :entries), "#{name} has no entries"
      assert Map.has_key?(type.fields, :page_info), "#{name} has no PageInfo"

      refute Enum.any?(
               [:page_number, :page_size, :total_pages, :total_count],
               &Map.has_key?(type.fields, &1)
             ),
             "#{name} exposes obsolete metadata"
    end
  end

  test "站内消息分页共用原扫描的 continuation" do
    page = Absinthe.Schema.lookup_type(Schema, :mailbox_page)

    assert Map.keys(page.fields) |> Enum.sort() == [
             :__typename,
             :continuation,
             :entries,
             :pending
           ]

    query = Absinthe.Schema.lookup_type(Schema, :query)

    for name <- [:paged_mentions, :paged_notifications] do
      field = Map.fetch!(query.fields, name)
      assert field.type == :mailbox_page
      assert Map.has_key?(field.args, :pagi)
      refute Map.has_key?(field.args, :filter)
    end
  end

  test "引用列表与图分页共用独立的公开游标" do
    for name <- [
          :artiment_mention_page,
          :mentions_graph_page,
          :mentions_graph_article_comments_page
        ] do
      page = Absinthe.Schema.lookup_type(Schema, name)
      assert Map.has_key?(page.fields, :has_next_page)
      assert Map.has_key?(page.fields, :end_cursor)
      refute Map.has_key?(page.fields, :revision)
      refute Map.has_key?(page.fields, :page_info)
    end

    query = Absinthe.Schema.lookup_type(Schema, :query)
    refute Map.has_key?(query.fields, :mentioned_comment)
    refute Map.has_key?(query.fields, :mentions_graph_revision)
  end

  test "obsolete pagination types and entry points are deleted" do
    for name <-
          ~w(paged_posts paged_blogs paged_docs paged_changelogs paged_comments paged_users pagi_filter common_paged_filter paged_posts_filter community_application_connection community_application_event_connection report_page report_filter abuse_report abuse_report_case paged_mailbox_mentions paged_mailbox_notifications mailbox_mentions_filter mailbox_notifications_filter)a do
      assert is_nil(Absinthe.Schema.lookup_type(Schema, name)), "obsolete type #{name} remains"
    end

    query = Absinthe.Schema.lookup_type(Schema, :query)

    for field <-
          ~w(paged_posts paged_blogs paged_docs paged_changelogs paged_categories)a do
      refute Map.has_key?(query.fields, field), "obsolete query #{field} remains"
    end
  end

  test "business filters cannot carry a second pagination grammar" do
    for name <-
          ~w(post_filter changelog_filter article_page_filter communities_filter user_list_filter community_asset_filter trash_filter community_applications_filter)a do
      type = Absinthe.Schema.lookup_type(Schema, name)
      assert type, "missing filter #{name}"

      refute Enum.any?(
               [:page, :size, :first, :after, :config_revision],
               &Map.has_key?(type.fields, &1)
             ),
             "#{name} mixes positions and business filters"
    end

    assert {:ok, %{errors: errors}} =
             Absinthe.run(
               "{postPage(filter: {community: \"xx\", page: 1}) {entries {innerId}}}",
               Schema
             )

    assert Enum.any?(errors, &String.contains?(&1.message, "page"))
  end

  test "community mode is scalar and obsolete full-list fields are absent" do
    dashboard = Absinthe.Schema.lookup_type(Schema, :dsb)
    assert Map.has_key?(dashboard.fields, :pagi_mode)
    assert Map.has_key?(dashboard.fields, :pagi_revision)
    refute Map.has_key?(dashboard.fields, :pagination)
    refute Map.has_key?(Absinthe.Schema.lookup_type(Schema, :community).fields, :admins)
    refute Map.has_key?(Absinthe.Schema.lookup_type(Schema, :category).fields, :communities)
  end

  test "Article list types are Lite projections" do
    meta = Absinthe.Schema.lookup_type(Schema, :article_lite_meta)
    fields = Map.keys(meta.fields) -- [:__typename]

    assert Enum.sort(fields) == [
             :latest_upvoted_users,
             :upvote_preview_pending,
             :upvote_preview_revision
           ]

    for name <- ~w(post_lite blog_lite changelog_lite doc_lite)a do
      type = Absinthe.Schema.lookup_type(Schema, name)

      assert %Absinthe.Type.NonNull{of_type: :article_lite_meta} = type.fields.meta.type

      for field <- [:body, :article_stats, :assets, :viewer_has_upvoted, :viewer_has_collected] do
        refute Map.has_key?(type.fields, field), "#{name} exposes #{field}"
      end
    end
  end
end
