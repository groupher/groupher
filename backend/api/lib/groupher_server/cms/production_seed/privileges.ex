defmodule GroupherServer.CMS.ProductionSeed.Privileges do
  @moduledoc """
  Tracks seed-owned Global rows and confines temporary root to a transaction.

  The run owner serializes bootstrap and cleanup. Temporary elevation is never
  committed: it is restored before returning to the transaction owner.

      seed transaction -> owned Passport rows -> temporary root -> restore
  """
  import Ecto.Query

  alias GroupherServer.{Accounts, CMS, Messaging, Passport, Repo}
  alias Accounts.Model.User
  alias CMS.Articles.MutationLock

  @platform_permissions Map.new(
                          ~w(review.platform.read review.platform.decide review.platform.configure),
                          &{&1, true}
                        )

  def provision_global_passports!(users, manifest) do
    Passport.seed_global_provision!(users, manifest["globalPassports"] || %{}, %{
      "platform" => @platform_permissions
    })
  end

  defdelegate valid?(users, expected), to: Passport, as: :seed_globals_valid?
  defdelegate lock_owned!(users), to: Passport, as: :seed_global_lock!

  def lock_admins!(users, communities) do
    rows =
      Repo.all(
        from(a in CMS.Model.CommunityAdmin,
          where: a.user_id in ^Map.values(users) and a.community_id in ^Map.values(communities),
          order_by: [a.user_id, a.community_id],
          lock: "FOR UPDATE"
        )
      )

    {:ok, rows}
  end

  defdelegate globals_cleaned?(users), to: Passport, as: :seed_globals_cleaned?
  defdelegate delete_owned!(users, expected), to: Passport, as: :seed_global_delete!

  def provision_admins!(users, communities, expected, created_community_ids) do
    communities
    |> Enum.sort_by(fn {_slug, id} -> id end)
    |> Enum.into(%{}, fn {slug, community_id} ->
      user_id = users[if(slug == "mock", do: "adminMock", else: "adminDev")]

      admin =
        Repo.one(
          from(a in CMS.Model.CommunityAdmin,
            where: a.user_id == ^user_id and a.community_id == ^community_id,
            lock: "FOR UPDATE"
          )
        ) ||
          Repo.rollback(:seed_admin_missing)

      recorded = Map.get(expected, slug)

      recorded =
        if is_map(recorded) and recorded["communityId"] != community_id and
             is_nil(Repo.get(CMS.Model.Community, recorded["communityId"])) do
          nil
        else
          recorded
        end

      case recorded do
        nil ->
          admin =
            cond do
              admin.permissions == %{} and admin.is_lord and
                  community_id in created_community_ids ->
                admin

              cleaned_owned_admin?(admin, slug) ->
                restored =
                  admin
                  |> Ecto.Changeset.change(is_lord: true, revision: admin.revision + 1)
                  |> Repo.update!()

                {:ok, :invalidated} = invalidate_lords!([admin.user_id])
                restored

              true ->
                Repo.rollback(:seed_unexpected_permissions)
            end

          {slug, admin_snapshot(admin)}

        recorded ->
          unless admin_snapshot(admin) == recorded do
            Repo.rollback(:seed_unexpected_permissions)
          end

          {slug, recorded}
      end
    end)
  end

  defp cleaned_owned_admin?(admin, slug) do
    current = admin_snapshot(admin)

    admin.permissions == %{} and not admin.is_lord and
      Enum.any?(Repo.all(CMS.ProductionSeed.Run), fn run ->
        recorded = get_in(run.manifest, ["communityAdmins", slug])

        run.status == "closed" and run.manifest["cleanupMode"] in ["retain", "purge"] and
          is_map(recorded) and
          current ==
            Map.merge(recorded, %{
              "isLord" => false,
              "permissions" => %{},
              "revision" => recorded["revision"] + 1
            })
      end)
  end

  def admins_valid?(users, communities, expected, cleaned?) when is_map(expected) do
    ids = Map.values(users)
    community_ids = Map.values(communities)

    admins =
      Repo.all(
        from(a in CMS.Model.CommunityAdmin,
          where: a.user_id in ^ids and a.community_id in ^community_ids
        )
      )

    if cleaned? do
      Enum.all?(admins, &(not &1.is_lord and &1.permissions == %{}))
    else
      actual = Map.new(admins, &{&1.id, admin_snapshot(&1)})
      recorded = Map.new(expected, fn {_slug, row} -> {row["id"], row} end)
      actual == recorded and map_size(recorded) == map_size(communities)
    end
  end

  def admins_valid?(_, _, _, _), do: false

  def clear_admins!(users, communities, expected) do
    unless admins_valid?(users, communities, expected, false) do
      Repo.rollback(:seed_permissions_changed)
    end

    ids = Enum.map(Map.values(expected), & &1["id"])

    {count, _} =
      Repo.update_all(from(a in CMS.Model.CommunityAdmin, where: a.id in ^ids),
        set: [is_lord: false, permissions: %{}],
        inc: [revision: 1]
      )

    if count != length(ids), do: Repo.rollback(:seed_permissions_changed)

    {:ok, _} =
      invalidate_lords!(for row <- Map.values(expected), row["isLord"], do: row["userId"])

    {:ok, :pass}
  end

  defp invalidate_lords!([]), do: {:ok, :unchanged}

  defp invalidate_lords!(ids) do
    case Messaging.invalidate_inbox_access_in_transaction(ids, DateTime.utc_now()) do
      {:ok, :invalidated} = result -> result
      {:error, reason} -> Repo.rollback(reason)
    end
  end

  defdelegate with_temporary_root!(user_id, fun), to: Passport, as: :with_seed_root!

  def lock_resources!(manifest, bodies \\ []) do
    article_ids =
      (manifest["resources"] || %{})
      |> Map.values()
      |> Enum.map(& &1["articleId"])
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq()
      |> Enum.sort()

    {referenced_ids, mentioned_users} = referenced_targets!(bodies)
    article_ids = Enum.sort(Enum.uniq(article_ids ++ referenced_ids))
    community_ids = (manifest["communities"] || %{}) |> Map.values() |> Enum.uniq()

    with {:ok, :pass} <- MutationLock.admit(article_ids, community_ids, :exclusive),
         {:ok, :pass} <- MutationLock.lock_article_rows(article_ids),
         {:ok, :pass} <- lock_mentioned_users!(manifest, bodies, mentioned_users),
         true <- referenced_targets!(bodies) == {referenced_ids, mentioned_users} do
      {:ok, :pass}
    else
      false -> Repo.rollback(:seed_mention_targets_changed)
      {:error, reason} -> Repo.rollback(reason)
    end
  end

  defp referenced_targets!(bodies) do
    mentions =
      Enum.flat_map(bodies, fn {body, community_id} ->
        with true <- is_map(body) and is_integer(community_id),
             json when is_binary(json) <- Map.get(body, "json", Map.get(body, :json)),
             {:ok, ast} <- CMS.Artiment.PlateJSON.decode(json),
             {:ok, written} <- CMS.ArtimentMentions.Parser.mentions(ast),
             {:ok, mentions} <-
               CMS.ArtimentMentions.Capture.target_mentions(written, community_id) do
          mentions
        else
          _ -> Repo.rollback(:seed_invalid_mention_targets)
        end
      end)

    articles =
      Enum.flat_map(mentions, fn mention ->
        artiment = Map.get(mention, :artiment) || %{}
        parent = Map.get(mention, :parent_article) || %{}
        id = Map.get(artiment, :article_id) || Map.get(parent, :article_id)
        if is_binary(id), do: [id], else: []
      end)

    users =
      Enum.flat_map(mentions, fn mention ->
        if Map.get(mention, :mentioned_type) == :user and
             is_integer(Map.get(mention, :mentioned_id)) do
          [mention.mentioned_id]
        else
          []
        end
      end)

    {articles |> Enum.uniq() |> Enum.sort(), users |> Enum.uniq() |> Enum.sort()}
  end

  defp lock_mentioned_users!(_manifest, [], _users), do: {:ok, :pass}

  defp lock_mentioned_users!(manifest, _bodies, users) do
    ids = (Map.values(manifest["users"] || %{}) ++ users) |> Enum.uniq()
    lock_users!(ids)
    {:ok, :pass}
  end

  defp lock_users!(ids) do
    ids = Enum.sort(ids)

    locked =
      Repo.all(
        from(u in User, where: u.id in ^ids, order_by: u.id, lock: "FOR UPDATE", select: u.id)
      )

    if locked != ids, do: Repo.rollback(:seed_user_missing)
  end

  defp admin_snapshot(row) do
    %{
      "id" => row.id,
      "userId" => row.user_id,
      "communityId" => row.community_id,
      "revision" => row.revision,
      "isLord" => row.is_lord,
      "permissions" => row.permissions
    }
  end
end
