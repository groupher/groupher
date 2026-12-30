defmodule GroupherServer.Support.Factory do
  @moduledoc """
  This module defines the mock data/func to be used by
  tests that require insert some mock data to db.

  for example you can db_insert(:user) to insert user into db

  Business position:

      Test case
        -> Factory
        -> endpoint / fixture / Repo
  """
  import Helper.Utils, only: [done: 1]
  import GroupherServer.CMS.Artiment.Matcher
  alias GroupherServer.{Accounts, CMS, Messaging, Passport, Repo, ReviewBot, Support}
  alias Support.FakeData

  alias Accounts.Model.User

  alias CMS.Model.{
    Author,
    Category,
    Comment,
    Community,
    CommunityAdmin,
    CommunityTag,
    CommunityTagGroup
  }

  alias Passport.Model.GlobalPassport

  @default_article_meta CMS.Model.Embeds.ArticleMeta.default_meta()
  @default_emotions CMS.Model.Embeds.CommentEmotion.default_emotions()
  @retryable_constraints ["users_login_index"]

  use GroupherServer.Support.Factory.Articles
  use GroupherServer.Support.Factory.Oauth

  @doc "Builds rich-text fixtures containing an escaped safe sample or an untrusted script tag."
  def mock_xss_string(text \\ "blackmail")

  def mock_xss_string(:safe) do
    mock_rich_text("&lt;script&gt;blackmail&lt;/script&gt;")
  end

  def mock_xss_string(text) do
    mock_rich_text("<script>alert(#{text})</script>")
  end

  @doc "Builds comment fixture attributes with Plate JSON and a padded plain-text body."
  def mock_comment(text \\ "comment") do
    json = GroupherServer.Support.Factory.Articles.comment_rich_text(text)
    plain_text = String.pad_trailing(text, 10)

    %{
      json: json,
      markdown: "#{text}\n",
      html: "<p>#{text |> Plug.HTML.html_escape_to_iodata() |> IO.iodata_to_binary()}</p>",
      toc: [],
      plain_text: plain_text,
      digest: String.slice(text, 0, 500),
      body_hash: :crypto.hash(:sha256, json) |> Base.encode16(case: :lower),
      schema_version: CMS.Artiment.BodyBag.schema_version(),
      thumbnail: %{version: 1, blocks: [%{type: "paragraph", text: text}]}
    }
  end

  defp mock_meta(:comment) do
    %{body: mock_rich_text(), author: mock(:user)}
  end

  defp mock_meta(:mention) do
    unique_num = System.unique_integer([:positive, :monotonic])

    %{
      from_user: mock(:user),
      to_user: mock(:user),
      source_id: "1",
      source_type: "post",
      source_preview: "source_preview #{unique_num}."
    }
  end

  defp mock_meta(:author) do
    %{role: "normal", user: mock(:user)}
  end

  defp mock_meta(:community) do
    unique_num = System.unique_integer([:positive, :monotonic])
    random_num = Enum.random(0..2000)

    title = "community-#{random_num}-#{unique_num}"

    %{
      title: title,
      aka: title,
      desc: "community desc",
      slug: title,
      logo: "https://coderplanets.oss-cn-beijing.aliyuncs.com/icons/pl/elixir.svg",
      author: mock(:user),
      locale: "en"
    }
  end

  defp mock_meta(:category) do
    unique_num = System.unique_integer([:positive, :monotonic])

    %{
      title: "category#{unique_num}",
      slug: "category#{unique_num}",
      author: mock(:author)
    }
  end

  defp mock_meta(:community_tag) do
    unique_num = System.unique_integer([:positive, :monotonic])
    cheese = FakeData.cheese()
    tag_slug = build_slug(cheese, unique_num)

    %{
      title: "#{cheese}#{unique_num}",
      slug: tag_slug,
      thread: :post,
      color: :yellow,
      group: "cool",
      index: 0,
      community: mock(:community),
      author: mock(:author),
      extra: []
      # user_id: 1
    }
  end

  defp mock_meta(:user) do
    unique_num = System.unique_integer([:positive, :monotonic])
    unique_id = :rand.uniform(999_999_999)
    lower = random_lower_letter()
    upper = String.upcase(lower)

    %{
      login: "#{lower}user_#{unique_num}_#{unique_id}",
      nickname: "#{upper}user#{unique_num}_#{unique_id}",
      bio: FakeData.shakespeare(),
      avatar: FakeData.image_url(),
      email: "faker_#{unique_num}_#{unique_id}@gmail.com",
      __schema__: nil
    }
  end

  @doc "Builds default attributes for a supported fixture type and merges caller overrides."
  def mock_attrs(_, attrs \\ %{})
  def mock_attrs(:user, attrs), do: mock_meta(:user) |> Map.merge(attrs)
  def mock_attrs(:author, attrs), do: mock_meta(:author) |> Map.merge(attrs)

  def mock_attrs(:community, attrs), do: mock_meta(:community) |> Map.merge(attrs)
  def mock_attrs(:mention, attrs), do: mock_meta(:mention) |> Map.merge(attrs)

  def mock_attrs(:community_tag, attrs), do: mock_meta(:community_tag) |> Map.merge(attrs)
  def mock_attrs(:category, attrs), do: mock_meta(:category) |> Map.merge(attrs)
  def mock_attrs(:github_profile, attrs), do: mock_meta(:github_profile) |> Map.merge(attrs)

  def mock_attrs(:oauth_profile, attrs) do
    provider = Map.get(attrs, :provider) || Map.get(attrs, "provider") || "github"
    mock_meta({:oauth_profile, provider}) |> Map.merge(attrs)
  end

  def mock_attrs(thread, attrs) when thread in [:post, :changelog, :doc, :blog] do
    thread
    |> mock_meta()
    |> Map.merge(attrs)
    |> with_body_bag()
  end

  def mock_attrs(thread, attrs), do: mock_meta(thread) |> Map.merge(attrs)

  @doc "Resolves the Community for an Article projection using its community database id."
  def article_binding(%{community_id: community_id}) do
    GroupherServer.Repo.get!(Community, community_id)
  end

  def article_binding(%{community: %Community{} = community}), do: community

  def article_binding(%{communities: [%Community{} = community | _]}), do: community

  # NOTICE: avoid Recursive problem
  # this line of code will cause SERIOUS Recursive problem
  defp mock(:comment), do: Comment |> struct(mock_meta(:comment))
  defp mock(:author), do: Author |> struct(mock_meta(:author))
  defp mock(:category), do: Category |> struct(mock_meta(:category))
  defp mock(:community_tag), do: CommunityTag |> struct(mock_meta(:community_tag))

  defp mock(:user), do: User |> struct(mock_meta(:user))
  defp mock(:community), do: Community |> struct(mock_meta(:community))

  defp mock(thread) do
    with {:ok, info} <- match(thread) do
      info.model |> struct(mock_meta(thread))
    end
  end

  defp mock(factory_name, attributes) do
    factory_name |> mock() |> struct(attributes)
  end

  # """
  # not use changeset because in test we may insert some attrs which not in schema
  # like: views, insert/update ... to test filter-sort,when ...
  # """
  @doc "Inserts a fixture; Article threads use the production WorkingCopy/Snapshot boundary."
  def db_insert(factory_name, attributes \\ [])

  def db_insert(factory_name, attributes) when factory_name in [:post, :blog, :changelog, :doc] do
    attrs = attributes |> Enum.into(%{})
    community = Map.get(attrs, :community) || elem(db_insert(:community), 1)
    user = get_in(attrs, [:author, :user]) || elem(db_insert(:user), 1)

    public_attrs =
      mock_attrs(factory_name, attrs) |> Map.drop([:author, :community, :communities])

    if factory_name == :doc do
      create_published_doc(article_fixture_target(:doc, community), public_attrs, user)
    else
      create_published_article(community, factory_name, public_attrs, user)
    end
  end

  def db_insert(factory_name, attributes) do
    db_insert_with_retry(factory_name, attributes, 3)
  end

  defp ensure_test_system_root!(%User{id: user_id}) do
    passport = Repo.get_by(GlobalPassport, user_id: user_id) || %GlobalPassport{}

    passport
    |> GroupherServer.Passport.global_changeset(%{
      user_id: user_id,
      is_root: true,
      permissions: passport.permissions
    })
    |> Repo.insert_or_update!()
  end

  @doc "Creates a public Article fixture through the single-command Snapshot publisher."
  def create_published_article(community, thread, attrs, user, opts \\ [])

  def create_published_article(
        %Community{} = community,
        thread,
        attrs,
        %User{} = user,
        opts
      )
      when thread in [:post, :blog, :changelog] and is_map(attrs) and is_list(opts) do
    ensure_test_system_root!(user)
    actor = user
    attrs = with_body_bag(attrs)
    opts = Keyword.put_new(opts, :command_id, Ecto.UUID.generate())

    with {:ok, %{article: article}} <-
           CMS.Articles.create_and_publish_article(community, thread, attrs, actor, opts),
         {:ok, %{inner_id: inner_id}} <-
           CMS.Articles.Bindings.fetch_binding(article.id, community.id),
         {:ok, public} <-
           CMS.FrontDesk.article(%{
             community: community.slug,
             thread: thread,
             inner_id: inner_id
           }) do
      {:ok, public}
    end
  end

  def create_published_article(%Community{} = community, :doc, attrs, %User{} = user, _opts) do
    create_published_doc(article_fixture_target(:doc, community), attrs, user)
  end

  def create_published_article(_community, _thread, _attrs, _user, _opts) do
    {:error, :unsupported_article_thread}
  end

  defp db_insert_with_retry(factory_name, attributes, attempts_left) do
    factory_name
    |> mock(attributes)
    |> maybe_put_default_article_binding()
    |> maybe_put_default_tag_group()
    |> Repo.insert()
    |> ensure_community_lifecycle()
    |> ensure_community_review_configs()
    |> ensure_article_lifecycle()
  rescue
    e in Ecto.ConstraintError ->
      if retryable_constraint?(e) and attempts_left > 1 do
        db_insert_with_retry(factory_name, attributes, attempts_left - 1)
      else
        reraise e, __STACKTRACE__
      end
  end

  defp maybe_put_default_tag_group(%CommunityTag{group_id: nil, thread: thread} = tag)
       when not is_nil(thread) do
    community_id = tag.community_id || get_in(tag, [Access.key(:community), Access.key(:id)])

    if is_nil(community_id) do
      tag
    else
      put_default_tag_group(tag, community_id, thread)
    end
  end

  defp maybe_put_default_tag_group(record), do: record

  defp maybe_put_default_article_binding(record), do: record

  defp ensure_community_lifecycle({:ok, %Community{} = community} = result) do
    with {:ok, _lifecycle} <- CMS.Communities.Lifecycle.ensure_created(community.id) do
      result
    end
  end

  defp ensure_community_lifecycle(result), do: result

  defp ensure_community_review_configs({:ok, %Community{} = community} = result) do
    case Repo.transaction(fn -> ReviewBot.create_default_configs_for_community(community.id) end) do
      {:ok, {:ok, _configs}} -> result
      {:ok, {:error, reason}} -> {:error, reason}
      {:error, reason} -> {:error, reason}
    end
  end

  defp ensure_community_review_configs(result), do: result

  defp ensure_article_lifecycle(result), do: result

  defp put_default_tag_group(%CommunityTag{} = tag, community_id, thread) do
    title = tag.group || "Ungrouped"

    group =
      GroupherServer.Repo.get_by(CommunityTagGroup,
        community_id: community_id,
        thread: thread,
        title: title
      ) ||
        %CommunityTagGroup{}
        |> CommunityTagGroup.changeset(%{
          community_id: community_id,
          thread: thread,
          title: title
        })
        |> GroupherServer.Repo.insert!()

    %{tag | community_id: community_id, group_id: group.id}
  end

  defp retryable_constraint?(%Ecto.ConstraintError{type: :unique, constraint: constraint}) do
    to_string(constraint) in @retryable_constraints
  end

  defp retryable_constraint?(_), do: false

  defp random_lower_letter do
    <<Enum.random(?a..?z)::utf8>>
  end

  defp build_slug(prefix, unique_num) do
    prefix
    |> String.downcase()
    |> String.replace(~r/[^a-z0-9]+/u, "-")
    |> String.trim("-")
    |> case do
      "" -> "tag"
      value -> value
    end
    |> then(&"#{&1}-#{unique_num}")
  end

  @doc "Inserts `count` fixtures sequentially, optionally sleeping between inserts, then returns the inserted values."
  def db_insert_multi(factory_name, count, delay \\ 0) do
    results =
      Enum.reduce(1..count, [], fn _, acc ->
        Process.sleep(delay)
        {:ok, value} = db_insert(factory_name)
        acc ++ [value]
      end)

    results |> done
  end

  @images [
    "https://rmt.dogedoge.com/fetch/~/source/unsplash/photo-1557555187-23d685287bc3?ixid=MXwxMjA3fDB8MHxwaG90by1wYWdlfHx8fGVufDB8fHw%3D&amp;ixlib=rb-1.2.1&amp;auto=format&amp;fit=crop&amp;w=1000&amp;q=80",
    "https://rmt.dogedoge.com/fetch/~/source/unsplash/photo-1484399172022-72a90b12e3c1?ixid=MXwxMjA3fDB8MHxwaG90by1wYWdlfHx8fGVufDB8fHw%3D&amp;ixlib=rb-1.2.1&amp;auto=format&amp;fit=crop&amp;w=1000&amp;q=80",
    "https://images.unsplash.com/photo-1506034861661-ad49bbcf7198?ixlib=rb-1.2.1&ixid=MXwxMjA3fDB8MHxwaG90by1wYWdlfHx8fGVufDB8fHw%3D&auto=format&fit=crop&w=1350&q=80",
    "https://images.unsplash.com/photo-1614607206234-f7b56bdff6e7?ixid=MXwxMjA3fDB8MHxwaG90by1wYWdlfHx8fGVufDB8fHw%3D&ixlib=rb-1.2.1&auto=format&fit=crop&w=634&q=80",
    "https://images.unsplash.com/photo-1614526261139-1e5ebbd5086c?ixid=MXwxMjA3fDB8MHxwaG90by1wYWdlfHx8fGVufDB8fHw%3D&ixlib=rb-1.2.1&auto=format&fit=crop&w=1350&q=80",
    "https://images.unsplash.com/photo-1614366559478-edf9d1cc4719?ixid=MXwxMjA3fDB8MHxwaG90by1wYWdlfHx8fGVufDB8fHw%3D&ixlib=rb-1.2.1&auto=format&fit=crop&w=634&q=80",
    "https://images.unsplash.com/photo-1614588108027-22a021c8d8e1?ixid=MXwxMjA3fDB8MHxwaG90by1wYWdlfHx8fGVufDB8fHw%3D&ixlib=rb-1.2.1&auto=format&fit=crop&w=1349&q=80",
    "https://images.unsplash.com/photo-1614522407266-ad3c5fa6bc24?ixid=MXwxMjA3fDB8MHxwaG90by1wYWdlfHx8fGVufDB8fHw%3D&ixlib=rb-1.2.1&auto=format&fit=crop&w=1352&q=80",
    "https://images.unsplash.com/photo-1601933470096-0e34634ffcde?ixid=MXwxMjA3fDF8MHxwaG90by1wYWdlfHx8fGVufDB8fHw%3D&ixlib=rb-1.2.1&auto=format&fit=crop&w=1350&q=80",
    "https://images.unsplash.com/photo-1614598943918-3d0f1e65c22c?ixid=MXwxMjA3fDB8MHxwaG90by1wYWdlfHx8fGVufDB8fHw%3D&ixlib=rb-1.2.1&auto=format&fit=crop&w=1350&q=80",
    "https://images.unsplash.com/photo-1614542530265-7a46ededfd64?ixid=MXwxMjA3fDB8MHxwaG90by1wYWdlfHx8fGVufDB8fHw%3D&ixlib=rb-1.2.1&auto=format&fit=crop&w=634&q=80"
  ]

  @doc "mock image"
  @spec mock_image(non_neg_integer()) :: String.t()
  def mock_image(index \\ 0) do
    Enum.at(@images, index)
  end

  @doc "mock images"
  @spec mock_images(non_neg_integer()) :: [String.t()]
  def mock_images(count \\ 1) do
    @images |> Enum.slice(0, count)
  end

  @doc "Persists a post mention fixture from one user to another through Messaging."
  def mock_mention_for(user, from_user) do
    {:ok, post} = db_insert(:post)

    mention_attr = %{
      thread: :post,
      title: post.title,
      article_id: post.id,
      comment_id: nil,
      block_linker: ["tmp"],
      inserted_at: post.updated_at |> DateTime.truncate(:second),
      updated_at: post.updated_at |> DateTime.truncate(:second)
    }

    mention_contents = [
      Map.merge(mention_attr, %{from_user_id: from_user.id, to_user_id: user.id})
    ]

    Messaging.send_mention(post, mention_contents, from_user)
  end

  @doc "Persists an upvote notice fixture for a generated post through Messaging."
  def mock_notification_for(user, from_user) do
    {:ok, post} = db_insert(:post)

    notify_attrs = %{
      thread: :post,
      article_id: post.id,
      title: post.title,
      type: :upvote,
      user_id: user.id,
      read: false
    }

    Messaging.send_notice(notify_attrs, from_user)
  end

  @doc "Creates a user and community fixture and returns the Communities create result."
  def mock_community do
    {:ok, user} = db_insert(:user)
    community_attrs = mock_attrs(:community) |> Map.merge(%{user: user})

    CMS.Communities.create(community_attrs, user, Ecto.UUID.generate())
  end

  @doc "Creates a community fixture for the supplied user, merging caller attributes over defaults."
  def mock_community(%User{} = user, attrs \\ %{}) do
    community_attrs = mock_attrs(:community) |> Map.merge(%{user: user}) |> Map.merge(attrs)

    CMS.Communities.create(community_attrs, user, Ecto.UUID.generate())
  end

  @doc "Creates a user, community, and published Article fixture; returns `{community, article, attrs, user}`."
  def mock_article(thread) do
    {:ok, user} = db_insert(:user)

    community_attrs = mock_attrs(:community) |> Map.merge(%{user: user})
    {:ok, community} = CMS.Communities.create(community_attrs, user, Ecto.UUID.generate())

    community = article_fixture_target(thread, community)
    attrs = mock_attrs(thread, %{community_id: community.id, author: %{user: user}})

    {:ok, article} =
      if thread == :doc do
        create_published_doc(community, attrs, user)
      else
        create_published_article(community, thread, attrs, user)
      end

    {community, article, attrs, user}
  end

  @doc "Creates a published Article fixture and returns `{community, article, attrs, user}`."
  def mock_article(thread, opts)

  def mock_article(thread, preload: []), do: mock_article(thread)

  def mock_article(thread, preload: preload) do
    {community, article, attrs, user} = mock_article(thread)

    # Stable Article creation already returns the public projection with its
    # canonical author, community, lifecycle, tags and ArticleBinding bindings.
    # The historical helper reloaded a thread-specific physical row here; that
    # would incorrectly cast the stable UUID to the removed integer identity.
    _requested_bindings = preload
    {community, article, attrs, user}
  end

  @doc "Creates a published Article fixture in an existing community for the supplied author."
  def mock_article(thread, %Community{} = community, %User{} = user) do
    community = article_fixture_target(thread, community)
    attrs = mock_attrs(thread, %{community_id: community.id, author: %{user: user}})

    {:ok, article} =
      if thread == :doc do
        create_published_doc(community, attrs, user)
      else
        create_published_article(community, thread, attrs, user)
      end

    {community, article, attrs, user}
  end

  defp article_fixture_target(:doc, %{docs_collection_id: nil} = community) do
    {:ok, target} = CMS.Docs.Collections.ensure_default(community)
    target
  end

  defp article_fixture_target(_thread, community), do: community

  defp create_published_doc(community, attrs, user) do
    doc_permissions = %{"doc.queue.publish" => true, "doc.queue.write" => true}

    case Repo.get_by(CommunityAdmin, user_id: user.id, community_id: community.id) do
      %CommunityAdmin{} = member ->
        member
        |> CommunityAdmin.changeset(%{
          permissions: Map.merge(member.permissions, doc_permissions)
        })
        |> Repo.update!()

      nil ->
        %CommunityAdmin{}
        |> CommunityAdmin.changeset(%{
          user_id: user.id,
          community_id: community.id,
          permissions: doc_permissions
        })
        |> Repo.insert!()
    end

    attrs =
      attrs
      |> with_body_bag()
      |> Map.take([:title, :slug, :digest, :body_bag, :cover, :cover_edit, :tag_ids])

    CMS.Seeds.Docs.create(community, attrs, user, Ecto.UUID.generate())
  end

  defp with_body_bag(%{body: body} = attrs) when is_binary(body) do
    Map.put(attrs, :body_bag, mock_body_bag(body))
  end

  defp with_body_bag(attrs), do: attrs
end
