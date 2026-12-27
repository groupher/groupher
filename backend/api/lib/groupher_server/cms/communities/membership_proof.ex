defmodule GroupherServer.CMS.Communities.MembershipProof do
  @moduledoc """
  隔离的普通成员连续性证明。仅供信任来源在自有事务中调用。

      社区 Lifecycle 锁 -> 域锁 -> 不可变操作凭据
      原发生边界 + 原实例 + 当前 Gate -> 待发资格
      当前实例 + 当前 Gate -> 已确认历史的成员条件

  这里没有私有社区设置、管理权限委托、实际发布或消息投递。
  """
  import Ecto.Query

  alias GroupherServer.{Accounts, CMS, Repo}
  alias CMS.Gate.Context.Scope.Community, as: CommunityContext
  alias CMS.Model.{Community, CommunityAdmin, CommunityLifecycle}
  alias CMS.Model.MembershipProof.{Domain, Entry}
  alias Accounts.Model.User

  @test_build Application.compile_env(:groupher_server, :env) == :test
  @max_batch 100

  @doc "显式建立隔离域，缺少稳定身份或当前生命周期时拒绝。"
  def open_in_transaction(community, actor) do
    with {:ok, site} <- lock_site(community),
         {:ok, authority} <- authorize(site, actor) do
      case lock_domain(site) do
        {:ok, domain} ->
          {:ok, domain}

        {:error, :unknown_domain} ->
          Repo.insert(%Domain{
            community_id: site.id,
            community_ref: site.ref,
            opened_by_id: actor.id,
            authority_id: authority.id,
            authority_revision: authority.revision
          })
      end
    end
  end

  @doc """
  在同一受信事务中登记加入、退出或发生。重放只返回原凭据。

      change_in_transaction(site, owner, {operation_ref, step_ref}, 0, {:grant, user_id})
      change_in_transaction(site, owner, {operation_ref, step_ref}, 1, {:occurrence, occurrence_ref})
      change_in_transaction(site, owner, {operation_ref, step_ref}, 2, {:revoke, user_id, membership_id})
  """
  def change_in_transaction(community, actor, {operation_ref, step_ref}, expected, action)
      when is_integer(expected) and expected >= 0 do
    with {:ok, operation} <- uuid(operation_ref),
         {:ok, step} <- uuid(step_ref),
         {:ok, intent} <- intent(action),
         {:ok, site} <- lock_site(community),
         {:ok, authority} <- authorize(site, actor),
         {:ok, domain} <- lock_domain(site) do
      attrs =
        Map.merge(intent, %{
          operation_ref: operation,
          step_ref: step,
          actor_id: actor.id,
          authority_id: authority.id,
          authority_revision: authority.revision
        })

      case Repo.get_by(Entry, community_id: site.id, operation_ref: operation, step_ref: step) do
        nil -> append(domain, expected, attrs)
        existing -> replay(existing, domain, expected, attrs)
      end
    end
  end

  def change_in_transaction(_, _, _, _, _), do: {:error, :invalid_membership_proof}

  @doc "按发生身份批量取原实例，结果只在当前事务有效。"
  def discover_in_transaction(community, occurrence_ref, user_ids) do
    with {:ok, users} <- users(user_ids),
         {:ok, occurrence} <- uuid(occurrence_ref),
         {:ok, domain} <- locked(community),
         {:ok, anchor} <- anchor(domain, occurrence) do
      evaluate(domain, users, anchor.boundary)
    end
  end

  @doc "首次投递前逐一核对原实例，不以当前用户身份替换原凭据。"
  def verify_in_transaction(community, occurrence_ref, expected)
      when is_map(expected) and map_size(expected) > 0 do
    with true <- Enum.all?(Map.values(expected), &positive?/1),
         {:ok, facts} <- discover_in_transaction(community, occurrence_ref, Map.keys(expected)) do
      {:ok, Map.new(facts, fn {user, fact} -> {user, verify_instance(fact, expected[user])} end)}
    else
      false -> {:error, :invalid_membership_proof}
      error -> error
    end
  end

  def verify_in_transaction(_, _, _), do: {:error, :invalid_membership_proof}

  @doc "只返回当前成员条件。已交付历史还需由调用方核对原收件人、凭据与资源。"
  def current_in_transaction(community, user_ids) do
    with {:ok, users} <- users(user_ids),
         {:ok, domain} <- locked(community) do
      evaluate(domain, users, domain.boundary)
    end
  end

  defp locked(community) do
    with {:ok, site} <- lock_site(community) do
      lock_domain(site)
    end
  end

  defp lock_site(%Community{id: id, ref: ref})
       when is_integer(id) and id > 0 and is_binary(ref) and ref != "" do
    with true <-
           @test_build and
             Application.get_env(:groupher_server, :isolated_membership_proof) == true,
         true <- Repo.in_transaction?(),
         %Community{} = site <-
           Repo.one(
             from(c in Community, where: c.id == ^id and c.ref == ^ref, lock: "FOR UPDATE")
           ),
         %CommunityLifecycle{} <-
           Repo.one(
             from(l in CommunityLifecycle, where: l.community_id == ^id, lock: "FOR UPDATE")
           ) do
      {:ok, site}
    else
      false -> {:error, :membership_proof_disabled}
      nil -> {:error, :unknown_domain}
    end
  end

  defp lock_site(_), do: {:error, :invalid_membership_proof}

  defp authorize(%Community{user_id: id} = site, %User{id: id} = actor) do
    with {:ok, _} <- CMS.Gate.check_community_workflow_in_transaction(actor, :update, site),
         %CommunityAdmin{} = authority <-
           Repo.one(
             from(a in CommunityAdmin,
               where: a.community_id == ^site.id and a.user_id == ^id and a.is_lord,
               lock: "FOR UPDATE"
             )
           ) do
      {:ok, authority}
    else
      _ -> {:error, :membership_authority_required}
    end
  end

  defp authorize(_, _), do: {:error, :membership_authority_required}

  defp lock_domain(%Community{id: id, ref: ref}) do
    case Repo.one(from(d in Domain, where: d.community_id == ^id, lock: "FOR UPDATE")) do
      %Domain{community_ref: ^ref} = domain -> {:ok, domain}
      _ -> {:error, :unknown_domain}
    end
  end

  defp readable(%{community_id: id, community_ref: ref}) do
    case CMS.Gate.scope(Community, nil, :read, CommunityContext.public()) do
      %Ecto.Query{} = query ->
        if Repo.exists?(from(c in query, where: c.id == ^id and c.ref == ^ref)) do
          {:ok, :pass}
        else
          {:error, :unavailable}
        end

      {:error, _} = error ->
        error
    end
  end

  defp intent({:grant, user_id}) when is_integer(user_id) and user_id > 0 do
    {:ok, %{action: :grant, user_id: user_id, membership_id: nil, occurrence_ref: nil}}
  end

  defp intent({:revoke, user_id, id})
       when is_integer(user_id) and user_id > 0 and is_integer(id) and id > 0 do
    {:ok, %{action: :revoke, user_id: user_id, membership_id: id, occurrence_ref: nil}}
  end

  defp intent({:occurrence, ref}) do
    with {:ok, occurrence} <- uuid(ref) do
      {:ok, %{action: :occurrence, user_id: nil, membership_id: nil, occurrence_ref: occurrence}}
    end
  end

  defp intent(_), do: {:error, :invalid_membership_proof}

  defp replay(entry, domain, expected, attrs) do
    if entry.community_id == domain.community_id and entry.boundary == expected + 1 and
         Map.take(entry, Map.keys(attrs)) == attrs do
      {:ok, entry}
    else
      {:error, :membership_operation_conflict}
    end
  end

  defp append(%Domain{boundary: boundary}, expected, _) when boundary != expected do
    {:error, :membership_boundary_conflict}
  end

  defp append(domain, expected, attrs) do
    with {:ok, details} <- admissible(domain, attrs) do
      entry = Map.merge(attrs, details)
      entry = Map.merge(entry, %{community_id: domain.community_id, boundary: expected + 1})

      case Repo.insert_all(Entry, [entry], on_conflict: :nothing, returning: true) do
        {1, [receipt]} ->
          Repo.update!(Ecto.Changeset.change(domain, boundary: receipt.boundary))
          {:ok, receipt}

        {0, []} ->
          {:error, :membership_operation_conflict}
      end
    end
  end

  defp admissible(domain, %{action: :occurrence}) do
    with {:ok, :pass} <- readable(domain) do
      {:ok, %{}}
    end
  end

  defp admissible(domain, %{action: :grant, user_id: user, actor_id: actor}) do
    with true <- user != actor,
         %User{} <- Repo.one(from(u in User, where: u.id == ^user, lock: "FOR SHARE")),
         false <-
           Repo.exists?(
             from(a in CommunityAdmin,
               where: a.community_id == ^domain.community_id and a.user_id == ^user
             )
           ),
         [] <- grants(domain, [user], domain.boundary) do
      {:ok, %{}}
    else
      _ -> {:error, :membership_grant_conflict}
    end
  end

  defp admissible(domain, %{action: :revoke, user_id: user, membership_id: id}) do
    case grants(domain, [user], domain.boundary) do
      [{^user, ^id, boundary, nil}] -> {:ok, %{grant_boundary: boundary}}
      _ -> {:error, :membership_revoke_conflict}
    end
  end

  defp anchor(domain, occurrence) do
    case Repo.get_by(Entry, community_id: domain.community_id, occurrence_ref: occurrence) do
      %Entry{action: :occurrence, boundary: boundary} = entry when boundary <= domain.boundary ->
        {:ok, entry}

      _ ->
        {:error, :unknown_occurrence}
    end
  end

  defp grants(domain, ids, boundary) do
    Repo.all(
      from(start in Entry,
        left_join: stop in Entry,
        on: stop.membership_id == start.id,
        where:
          start.community_id == ^domain.community_id and start.action == :grant and
            start.user_id in ^ids and start.boundary <= ^boundary and
            (is_nil(stop.id) or stop.boundary > ^boundary),
        select: {start.user_id, start.id, start.boundary, stop.boundary}
      )
    )
  end

  defp evaluate(domain, users, boundary) do
    rows = grants(domain, users, boundary)

    with true <- length(rows) == length(Enum.uniq_by(rows, &elem(&1, 0))),
         {:ok, availability} <- availability(domain) do
      facts = Map.new(users, &{&1, %{status: :not_member, membership_id: nil}})

      result =
        Enum.reduce(rows, facts, fn {user, id, _, ended}, acc ->
          status = if is_nil(ended), do: availability, else: :terminated
          Map.put(acc, user, %{status: status, membership_id: id})
        end)

      {:ok, result}
    else
      false -> {:error, :ambiguous_membership}
      error -> error
    end
  end

  defp availability(domain) do
    case readable(domain) do
      {:ok, :pass} -> {:ok, :eligible}
      {:error, :unavailable} -> {:ok, :unavailable}
      error -> error
    end
  end

  defp verify_instance(%{membership_id: id} = fact, id), do: fact
  defp verify_instance(_, _), do: %{status: :unverified, membership_id: nil}

  defp users(ids) when is_list(ids) and length(ids) in 1..@max_batch do
    if Enum.all?(ids, &positive?/1) and length(ids) == length(Enum.uniq(ids)) do
      {:ok, ids}
    else
      {:error, :invalid_membership_proof}
    end
  end

  defp users(_), do: {:error, :invalid_membership_proof}

  defp positive?(id), do: is_integer(id) and id > 0 and id <= 9_223_372_036_854_775_807

  defp uuid(ref) when is_binary(ref) and byte_size(ref) == 36 do
    case Ecto.UUID.cast(ref) do
      {:ok, value} -> {:ok, value}
      :error -> {:error, :invalid_membership_proof}
    end
  end

  defp uuid(_), do: {:error, :invalid_membership_proof}
end
