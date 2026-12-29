defmodule GroupherServer.CMS.Widgets.Workflow do
  @moduledoc """
  Serializes installation changes and their audit records under the community Lord membership lock.

      Lord session -> membership and installation lock -> configuration and audit commit
  """
  import Ecto.Query
  alias GroupherServer.{Accounts, CMS, Repo}
  alias CMS.Model.{CommunityAdmin, CommunityWidget, CommunityWidgetEvent}
  alias CMS.Gate.PassportAccess.ErrorCat
  alias CMS.Widgets.{Appearance, Policy}

  def settings(community, user), do: manage(community, user, & &1)

  def save(community, user, args) do
    manage(community, user, fn existing ->
      with {:ok, origins} <- Policy.origins(args.allowed_origins),
           {:ok, keys} <-
             Policy.query_keys(
               Map.get(
                 args,
                 :url_query_allowlist,
                 (existing && existing.url_query_allowlist) || []
               )
             ),
           {:ok, site_name} <-
             site_name(Map.get(args, :site_name, existing && existing.site_name)),
           {:ok, appearance} <-
             Appearance.validate(
               args[:theme] || (existing && existing.theme) || "system",
               args[:wallpaper] || (existing && existing.wallpaper) || "amber-mauve"
             ) do
        changes =
          Map.merge(appearance, %{
            enabled: args.enabled,
            allowed_origins: origins,
            capture_environment:
              Map.get(
                args,
                :capture_environment,
                (existing && existing.capture_environment) || false
              ) == true,
            url_query_allowlist: keys,
            site_name: site_name
          })

        persist(existing, changes, community.id, user.id)
      else
        {:error, reason} ->
          Repo.rollback(CMS.ErrorCat.invalid_requirement(reason))
      end
    end)
  end

  defp site_name(nil), do: {:ok, nil}

  defp site_name(value) when is_binary(value) do
    name = String.trim(value)

    cond do
      name == "" ->
        {:ok, nil}

      length(String.to_charlist(name)) > 80 or String.contains?(name, ["\n", "\r"]) ->
        {:error, "Invalid site name"}

      true ->
        {:ok, name}
    end
  end

  defp site_name(_), do: {:error, "Invalid site name"}

  def rotate(community, user, expected_id) do
    manage(community, user, fn
      %CommunityWidget{public_id: ^expected_id} = widget ->
        persist(widget, %{public_id: Policy.new_public_id()}, community.id, user.id)

      _ ->
        Repo.rollback(
          CMS.ErrorCat.invalid_requirement(
            "The Widget installation changed. Refresh before rotating its ID."
          )
        )
    end)
  end

  defp manage(community, user, action) do
    Repo.transaction(fn ->
      membership =
        Repo.one(
          from(m in CommunityAdmin,
            where: m.community_id == ^community.id and m.user_id == ^user.id and m.is_lord,
            lock: "FOR SHARE"
          )
        )

      if is_nil(membership), do: Repo.rollback(ErrorCat.permission_denied())
      # Lock the owner even on first save, when there is no installation row yet.
      Repo.one!(
        from(c in CMS.Model.Community,
          where: c.id == ^community.id,
          select: c.id,
          lock: "FOR UPDATE"
        )
      )

      action.(Repo.get_by(CommunityWidget, community_id: community.id))
    end)
  end

  defp persist(nil, changes, community_id, actor_id) do
    widget =
      %CommunityWidget{
        community_id: community_id,
        created_by_id: actor_id,
        updated_by_id: actor_id,
        public_id: Policy.new_public_id()
      }
      |> Ecto.Changeset.change(changes)
      |> Repo.insert!()

    audit(widget, actor_id, Map.merge(changes, %{created: true, public_id: widget.public_id}))
  end

  defp persist(widget, changes, _community_id, actor_id) do
    changeset = Ecto.Changeset.change(widget, changes)

    if map_size(changeset.changes) == 0 do
      widget
    else
      updated = changeset |> Ecto.Changeset.put_change(:updated_by_id, actor_id) |> Repo.update!()

      if Map.has_key?(changeset.changes, :public_id) or not updated.enabled or
           widget.allowed_origins -- updated.allowed_origins != [] do
        {:ok, _} = Accounts.revoke_widget_sessions(updated.id)
      end

      audit(updated, actor_id, changeset.changes)
    end
  end

  defp audit(widget, actor_id, changes) do
    Repo.insert!(%CommunityWidgetEvent{
      widget_id: widget.id,
      actor_id: actor_id,
      changes: changes
    })

    widget
  end
end
