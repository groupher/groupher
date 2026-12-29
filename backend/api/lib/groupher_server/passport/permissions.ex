defmodule GroupherServer.Passport.Permissions do
  @moduledoc """
  校验 Scope 的用户绑定、作用域权限和凭据授权上限。

      已验证身份 + Scope -> Passport.Permissions -> 授权结果
  """

  alias GroupherServer.{Accounts, Auth, Passport}
  alias Accounts.Model.{Credential, CredentialGrant, User}
  alias Auth.Actor
  alias Passport.Catalog
  alias Passport.Scope.{Article, Community, Global}

  @doc "发现与签发按可用线程计算授权，执行仍须提供实际线程。"
  def delegable?(actor, scope, action) do
    with {:ok, %{scope: :community, grantable: true, requires_thread: threads}} <-
           Catalog.get(action) do
      candidates = if map_size(threads) == 0, do: [nil], else: Map.keys(threads)
      Enum.any?(candidates, &(allowed?(actor, scope, action, &1) == {:ok, true}))
    else
      _ -> false
    end
  end

  @doc "Checks actor-bound Community facts for one Action."
  def allowed?(%Actor{credential: nil, user: user}, scope, action) do
    allowed?(user, scope, action)
  end

  def allowed?(%Actor{} = actor, scope, action), do: allowed?(actor, scope, action, nil)

  def allowed?(actor, %Community{} = scope, action) do
    allowed_community?(actor, scope, action)
  end

  def allowed?(actor, %Global{} = scope, action) do
    allowed_global?(actor, scope, action)
  end

  def allowed?(actor, %Article{} = scope, action) do
    allowed_article?(actor, scope, action)
  end

  def allowed?(_, _, _), do: {:error, :invalid_scope}

  def allowed?(%Actor{} = actor, %Community{community_id: id} = scope, action, thread) do
    if credential_allows?(actor, {:community, id}, action, thread) do
      allowed?(actor.user, scope, action, thread)
    else
      {:ok, false}
    end
  end

  def allowed?(%Actor{credential: nil, user: user}, scope, action, thread) do
    allowed?(user, scope, action, thread)
  end

  def allowed?(%Actor{}, _scope, _action, _thread), do: {:ok, false}

  def allowed?(actor, %Community{} = scope, action, thread) do
    allowed_community?(actor, scope, action, thread)
  end

  def allowed?(actor, %Global{} = scope, action, thread) do
    allowed_global?(actor, scope, action, thread)
  end

  def allowed?(_, _, _, _), do: {:error, :invalid_scope}

  @doc "Checks a Global action using actor-bound Global facts."
  def allowed_global?(actor, scope, action, thread \\ nil)

  def allowed_global?(
        %User{id: user_id},
        %Global{actor_id: user_id, global: global},
        action,
        thread
      )
      when is_integer(user_id) do
    with {:ok, %{scope: :global} = metadata} <- Catalog.get(action),
         {:ok, :pass} <- require_action_thread(metadata, thread),
         {:ok, requirements} <- Catalog.requirements(action, thread) do
      allowed =
        global.is_root or
          (Map.get(global.permissions, action) == true and
             Enum.all?(requirements, &(Map.get(global.permissions, &1) == true)))

      {:ok, allowed}
    else
      {:ok, _metadata} -> {:error, :permission_scope_mismatch}
      {:error, _reason} = error -> error
    end
  end

  def allowed_global?(_, _, _, _), do: {:error, :invalid_scope}

  @doc "Checks an action using already loaded, actor-bound Community facts."
  def allowed_community?(actor, scope, action, thread \\ nil)

  def allowed_community?(
        %User{id: user_id},
        %Community{actor_id: user_id, global: global, community: community},
        action,
        thread
      )
      when is_integer(user_id) do
    with {:ok, %{scope: :community} = metadata} <- Catalog.get(action),
         {:ok, :pass} <- require_action_thread(metadata, thread),
         {:ok, requirements} <- Catalog.requirements(action, thread) do
      allowed =
        global.is_root or community.is_lord or
          (Map.get(community.permissions, action) == true and
             Enum.all?(requirements, &(Map.get(community.permissions, &1) == true)))

      {:ok, allowed}
    else
      {:ok, _metadata} -> {:error, :permission_scope_mismatch}
      {:error, _reason} = error -> error
    end
  end

  def allowed_community?(_, _, _, _), do: {:error, :invalid_scope}

  @doc "Checks Article facts already bound to the current actor and Article."
  def allowed_article?(
        %User{id: user_id},
        %Article{
          actor_id: user_id,
          owner_user_id: owner_user_id,
          global: global,
          membership: membership
        },
        action
      )
      when is_integer(user_id) do
    with {:ok, %{scope: :article} = metadata} <- Catalog.get(action),
         {:ok, requirements} <- Catalog.requirements(action) do
      member_permissions = if membership, do: membership.permissions, else: %{}
      owner_allowed = owner_user_id == user_id and owner_article_action?(action)

      member_allowed =
        metadata.grantable and Map.get(member_permissions, action) == true and
          Enum.all?(requirements, &(Map.get(member_permissions, &1) == true))

      {:ok, global.is_root or owner_allowed or member_allowed}
    else
      {:ok, _metadata} -> {:error, :permission_scope_mismatch}
      {:error, _reason} = error -> error
    end
  end

  def allowed_article?(_, _, _), do: {:error, :invalid_scope}

  defp require_action_thread(%{requires_thread: requirements}, nil)
       when map_size(requirements) > 0 do
    {:error, :thread_required}
  end

  defp require_action_thread(_metadata, _thread), do: {:ok, :pass}

  @doc "Returns whether Article ownership can authorize an Action without a membership grant."
  def owner_article_action?(action) do
    case Catalog.get(action) do
      {:ok, %{scope: :article, owner_only: true}} -> true
      _ -> false
    end
  end

  def credential_allows?(%Actor{credential: nil}, _scope, _action, _thread), do: true

  def credential_allows?(
        %Actor{
          user: %User{id: user_id},
          credential: %Credential{id: credential_id, user_id: user_id},
          grants: grants
        },
        {:community, cid},
        action,
        thread
      )
      when is_integer(user_id) and is_integer(credential_id) and is_list(grants) do
    with {:ok, %{scope: :community, grantable: true}} <- Catalog.get(action),
         {:ok, required} <- Catalog.requirements(action, thread),
         %CredentialGrant{permissions: permissions} <-
           Enum.find(grants, fn
             %CredentialGrant{credential_id: ^credential_id, community_id: ^cid} -> true
             _ -> false
           end) do
      Enum.all?([action | required], &(Map.get(permissions, &1) == true))
    else
      _ -> false
    end
  end

  def credential_allows?(_, _, _, _), do: false
end
