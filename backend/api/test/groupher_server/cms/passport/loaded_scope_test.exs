defmodule GroupherServer.Test.CMS.Gate.PassportAccess.LoadedScopeTest do
  @moduledoc false
  use GroupherServer.TestMate, async: false

  alias GroupherServer.{Accounts, Auth, CMS, Passport, Repo}
  alias Accounts.Model.{Credential, CredentialGrant}
  alias Auth.Actor
  alias CMS.Model.{Article, ArticleCoAuthor, Author, CommunityAdmin}
  alias Passport.Model.GlobalPassport
  alias CMS.Gate.PassportAccess, as: Passport

  test "owner and root use actor bound Article facts without inventing membership" do
    {:ok, owner} = db_insert(:user)
    {:ok, other} = db_insert(:user)
    {:ok, root} = db_insert(:user)
    root_passport = Repo.get_by(GlobalPassport, user_id: root.id) || %GlobalPassport{}

    root_passport
    |> GlobalPassport.changeset(%{user_id: root.id, is_root: true})
    |> Repo.insert_or_update!()

    author = Repo.insert!(%Author{user_id: owner.id})
    article = %Article{id: Ecto.UUID.generate(), author: author}

    assert {:ok, owner_scope} = Passport.article_scope(owner, article)
    assert {:ok, true} = GroupherServer.Passport.allowed?(owner, owner_scope, "article.update")

    assert {:error, :article_membership_unavailable} =
             Passport.grant_in_transaction(owner, owner_scope, %{}, nil)

    assert {:error, :article_membership_unavailable} =
             Passport.revoke_in_transaction(owner, owner_scope, [], nil)

    assert {:error, :permission_scope_mismatch} =
             GroupherServer.Passport.allowed?(owner, owner_scope, "doc.queue.write")

    assert {:error, :unknown_action} =
             GroupherServer.Passport.allowed?(owner, owner_scope, "article.future")

    assert {:error, :invalid_scope} =
             GroupherServer.Passport.allowed?(other, owner_scope, "article.update")

    assert {:ok, other_scope} = Passport.article_scope(other, article)

    assert {:ok, false} = GroupherServer.Passport.allowed?(other, other_scope, "article.update")

    assert {:ok, root_scope} = Passport.article_scope(root, article)
    assert {:ok, true} = GroupherServer.Passport.allowed?(root, root_scope, "article.update")

    assert {:error, :invalid_scope} =
             Passport.article_scope(owner, %{article | author: %Ecto.Association.NotLoaded{}})
  end

  test "一次查询取得与各作用域相同的授权事实，缺席或被撤销的身份不会继承权限" do
    {community, public, _, owner} = mock_article(:post)
    article = Repo.get!(Article, public.id) |> Repo.preload(:author)
    {:ok, actor} = db_insert(:user)
    {:ok, stranger} = db_insert(:user)
    author = Repo.insert!(%Author{user_id: actor.id})
    global = Repo.insert!(%GlobalPassport{user_id: actor.id, is_root: true})
    admin = Repo.insert!(%CommunityAdmin{user_id: actor.id, community_id: community.id})

    member =
      Repo.insert!(%ArticleCoAuthor{
        article_id: article.id,
        author_id: author.id,
        joined_at: DateTime.utc_now(:second),
        permissions: %{"article.read_draft" => true}
      })

    missing_actor = %GroupherServer.Accounts.Model.User{id: -1}
    refute Repo.get(GroupherServer.Accounts.Model.User, missing_actor.id)

    for user <- [actor, owner, stranger, missing_actor] do
      assert {:ok, global_scope} = GroupherServer.Passport.global_scope(user)
      assert {:ok, community_scope} = Passport.community_scope(user, community)
      assert {:ok, article_scope} = Passport.article_scope(user, article)
      handler = make_ref()
      event = Repo.config()[:telemetry_prefix] ++ [:query]
      :ok = :telemetry.attach(handler, event, &__MODULE__.count_query/4, {self(), handler})

      try do
        assert {:ok,
                %{global: ^global_scope, community: ^community_scope, article: ^article_scope}} =
                 Passport.access_scopes(user, community, article)

        assert_received ^handler
        refute_received ^handler
      after
        :telemetry.detach(handler)
      end
    end

    for {scope, row} <- [{:global, global}, {:community, admin}, {:article, member}] do
      row |> Ecto.Changeset.change(permissions: %{"invalid.action" => true}) |> Repo.update!()

      assert {:error, {^scope, :unknown_action}} =
               Passport.access_scopes(actor, community, article)

      Repo.delete!(row)
    end

    assert {:ok, scopes} = Passport.access_scopes(actor, community, article)
    refute scopes.global.global.is_root
    assert is_nil(scopes.community.community.member_id)
    assert is_nil(scopes.article.membership)
  end

  @doc false
  def count_query(_event, _measurements, _metadata, {pid, tag}) when pid == self() do
    send(pid, tag)
  end

  def count_query(_event, _measurements, _metadata, _config), do: :ok

  test "a community grant only authorizes its own credential and user" do
    {:ok, owner} = db_insert(:user)
    {:ok, outsider} = db_insert(:user)
    {:ok, community} = mock_community(owner)
    {:ok, scope} = Passport.community_scope(owner, community)
    id = 31
    credential = %Credential{id: id, user_id: owner.id, mode: :api}

    grant = %CredentialGrant{
      credential_id: id,
      community_id: community.id,
      permissions: %{"analysis.web.read" => true}
    }

    actor = %Actor{user: owner, credential: credential, grants: [grant]}
    assert {:ok, true} = GroupherServer.Passport.allowed?(actor, scope, "analysis.web.read")

    assert {:ok, false} =
             GroupherServer.Passport.allowed?(
               %{actor | credential: %{credential | user_id: outsider.id}},
               scope,
               "analysis.web.read"
             )

    assert {:ok, false} =
             GroupherServer.Passport.allowed?(
               %{actor | grants: [%{grant | credential_id: id + 1}]},
               scope,
               "analysis.web.read"
             )
  end

  test "global scope rejects actor and scope mismatches" do
    {:ok, actor} = db_insert(:user)
    {:ok, other} = db_insert(:user)
    assert {:ok, scope} = GroupherServer.Passport.global_scope(actor)

    assert {:ok, false} =
             GroupherServer.Passport.allowed?(actor, scope, "community.application.review")

    assert {:error, :invalid_scope} =
             GroupherServer.Passport.allowed?(other, scope, "community.application.review")

    assert {:error, :permission_scope_mismatch} =
             GroupherServer.Passport.allowed?(actor, scope, "article.update")
  end

  test "authorization reads actual Global and Community rows with thread dependencies" do
    {:ok, actor} = db_insert(:user)
    {:ok, other} = db_insert(:user)
    {:ok, owner} = db_insert(:user)
    {:ok, community} = mock_community(owner)

    global =
      Repo.insert!(%GlobalPassport{
        user_id: actor.id,
        permissions: %{"community.application.review" => true}
      })

    admin =
      Repo.insert!(
        CMS.Model.CommunityAdmin.changeset(%CMS.Model.CommunityAdmin{}, %{
          user_id: actor.id,
          community_id: community.id,
          permissions: %{
            "community.article.hide" => true,
            "community.article.trash.read" => true
          }
        })
      )

    assert {:ok, global_scope} = GroupherServer.Passport.global_scope(actor)
    assert {:ok, community_scope} = Passport.community_scope(actor, community)
    assert global_scope.global.permissions == global.permissions
    assert community_scope.community.member_id == admin.id

    assert {:ok, true} =
             GroupherServer.Passport.allowed?(actor, global_scope, "community.application.review")

    assert {:ok, true} =
             GroupherServer.Passport.allowed?(
               actor,
               community_scope,
               "community.article.hide",
               :post
             )

    assert {:ok, false} =
             GroupherServer.Passport.allowed?(
               actor,
               community_scope,
               "community.article.hide",
               :doc
             )

    assert {:error, :thread_required} =
             GroupherServer.Passport.allowed?(actor, community_scope, "community.article.hide")

    assert {:error, :unknown_thread} =
             GroupherServer.Passport.allowed?(
               actor,
               community_scope,
               "community.article.hide",
               :unknown
             )

    assert {:error, :unknown_action} =
             GroupherServer.Passport.allowed?(actor, community_scope, "community.article.unknown")

    assert {:error, :invalid_scope} =
             GroupherServer.Passport.allowed?(
               other,
               community_scope,
               "community.article.hide",
               :post
             )
  end

  test "catalog is filtered by scope and unknown scopes fail closed" do
    assert {:ok, entries} = GroupherServer.Passport.catalog(:article)
    assert Enum.any?(entries, &(&1.action == "article.update"))
    assert Enum.all?(entries, &(&1.metadata.scope == :article))
    assert {:error, :invalid_scope} = GroupherServer.Passport.catalog(:unknown)
  end

  test "public authorization facade rejects unsupported scope values" do
    assert {:error, :invalid_scope} = GroupherServer.Passport.allowed?(nil, %{}, "article.update")

    assert {:error, :invalid_scope} =
             GroupherServer.Passport.allowed?(nil, %{}, "community.article.hide", :post)
  end

  test "Gate refuses malformed loaded Global facts rather than dropping them" do
    {community, public, _, actor} = mock_article(:post)
    article = Repo.get!(Article, public.id)

    actor.id
    |> then(&Repo.get_by!(GlobalPassport, user_id: &1))
    |> Ecto.Changeset.change(permissions: %{"unknown.action" => true})
    |> Repo.update!()

    assert {:ok, {:error, %ErrorCat.Error{reason: :permission_denied}}} =
             Repo.transaction(fn ->
               CMS.Gate.Access.Load.article_in_community(actor, community, :post, article)
             end)
  end

  test "transactional grants bind subject, scope, identity and expected revision" do
    {:ok, subject} = db_insert(:user)
    {:ok, other} = db_insert(:user)
    {:ok, owner} = db_insert(:user)
    {:ok, community} = mock_community(owner)

    member =
      Repo.insert!(
        CMS.Model.CommunityAdmin.changeset(%CMS.Model.CommunityAdmin{}, %{
          community_id: community.id,
          user_id: subject.id
        })
      )

    scope = %Passport.Scope.CommunityGrant{
      subject_id: subject.id,
      community_id: community.id,
      member: member
    }

    assert {:error, :invalid_scope} =
             Passport.grant_in_transaction(
               other,
               scope,
               %{"doc.queue.write" => true},
               member.revision
             )

    assert {:error, :permission_revision_conflict} =
             Passport.grant_in_transaction(
               subject,
               scope,
               %{"doc.queue.write" => true},
               member.revision + 1
             )

    assert {:ok, {:ok, updated}} =
             Repo.transaction(fn ->
               Passport.grant_in_transaction(
                 subject,
                 scope,
                 %{"doc.queue.write" => true},
                 member.revision
               )
             end)

    assert updated.permissions == %{"doc.queue.write" => true}

    assert {:ok, {:error, :permission_revision_conflict}} =
             Repo.transaction(fn ->
               Passport.revoke_in_transaction(
                 subject,
                 scope,
                 ["doc.queue.write"],
                 member.revision
               )
             end)

    fresh_scope = %{scope | member: updated}

    assert {:error, :invalid_scope} =
             Passport.revoke_in_transaction(subject, fresh_scope, %{}, updated.revision)

    assert {:ok, {:error, :unknown_action}} =
             Repo.transaction(fn ->
               Passport.revoke_in_transaction(subject, fresh_scope, [%{}], updated.revision)
             end)

    assert {:ok, {:ok, revoked}} =
             Repo.transaction(fn ->
               Passport.revoke_in_transaction(
                 subject,
                 fresh_scope,
                 ["doc.queue.write"],
                 updated.revision
               )
             end)

    assert revoked.permissions == %{}

    global = %GroupherServer.Passport.Scope.GlobalGrant{subject_id: subject.id, current: nil}

    assert {:error, :transaction_required} =
             Passport.grant_in_transaction(
               subject,
               global,
               %{"community.application.review" => true},
               nil
             )

    assert {:ok, {:ok, row}} =
             Repo.transaction(fn ->
               Passport.grant_in_transaction(
                 subject,
                 global,
                 %{"community.application.review" => true},
                 nil
               )
             end)

    assert row.permissions == %{"community.application.review" => true}

    assert {:ok, {:error, :permission_revision_conflict}} =
             Repo.transaction(fn ->
               Passport.grant_in_transaction(
                 subject,
                 global,
                 %{"community.application.review" => true},
                 nil
               )
             end)

    assert {:error, :invalid_scope} =
             Passport.grant_in_transaction(subject, scope, [], member.revision)
  end

  test "Gate Community context loads only the current actor's scoped admin facts" do
    {:ok, owner} = db_insert(:user)
    {:ok, subject} = db_insert(:user)
    {:ok, outsider} = db_insert(:user)
    {:ok, community} = mock_community(owner)

    member =
      Repo.insert!(
        CMS.Model.CommunityAdmin.changeset(%CMS.Model.CommunityAdmin{}, %{
          user_id: subject.id,
          community_id: community.id,
          permissions: %{"doc.queue.write" => true}
        })
      )

    assert {:ok, {:ok, context}} =
             Repo.transaction(fn -> CMS.Gate.Access.Load.community(subject, community) end)

    scope = context.community_passport_scope
    assert scope.actor_id == subject.id
    assert scope.community_id == community.id
    assert scope.community.member_id == member.id
    assert scope.community.revision == member.revision
    assert {:ok, true} = GroupherServer.Passport.allowed?(subject, scope, "doc.queue.write", :doc)

    assert {:error, :invalid_scope} =
             GroupherServer.Passport.allowed?(outsider, scope, "doc.queue.write", :doc)
  end
end
