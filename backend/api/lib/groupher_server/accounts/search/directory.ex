defmodule GroupherServer.Accounts.Search.Directory do
  @moduledoc """
  公开用户目录与编辑器候选。提及入口必须携带已授权目标范围。

      Accounts -> 用途与目标范围 -> 公开字段检索 -> 分页或建议
  """

  import Ecto.Query
  alias GroupherServer.{Accounts, Repo, Search}
  alias Accounts.Model.User

  @max_id 9_223_372_036_854_775_807
  @fields %{
    login: %{
      type: :text,
      ops: [:contains, :prefix],
      nullable: false,
      source: {:field, :user, :login}
    },
    nickname: %{
      type: :text,
      ops: [:contains, :prefix],
      nullable: true,
      source: {:field, :user, :nickname}
    }
  }
  @specification %{
    resource: :user,
    scoped: false,
    suggest: true,
    modes: [:offset],
    keywords: [:login, :nickname],
    fields: @fields,
    schema: User,
    sorts: [id: :desc],
    default_sort: {:id, :desc}
  }

  @doc "用户目录只提供公开身份字段。"
  def search_resources, do: [@specification]

  @doc "身份或用途缺证时不开放用户资源。"
  def search_capabilities(ctx) do
    scopes =
      case audience(ctx) do
        {:ok, _} ->
          [
            %{
              community: nil,
              selectors: %{},
              fields: Map.new(@fields, fn {field, spec} -> {field, spec.ops} end),
              sorts: @specification.sorts
            }
          ]

        {:error, _} ->
          []
      end

    {:ok, %{user: scopes}}
  end

  @doc "按用户 ID 降序分页。"
  def search(query, ctx, pagi), do: execute(query, ctx, pagi)

  @doc "建议先限制授权目标，再执行匹配和限量。"
  def suggest(query, ctx), do: execute(query, ctx, :suggest)

  defp execute(%{resource: :user} = query, ctx, paging) do
    with {:ok, scope} <- audience(ctx) do
      base = from(user in User, as: :user, select: map(user, [:id, :login, :nickname, :avatar]))

      eligible =
        case scope do
          :public -> base
          ids -> where(base, [user], user.id in ^ids)
        end

      Search.direct(eligible, query, ctx, paging, @specification)
    end
  end

  defp execute(_, _, _), do: {:error, :capability_unavailable}

  defp audience(%Search.Ctx{purpose: :global_search, entry: entry})
       when entry in [:global, :suggest] do
    {:ok, :public}
  end

  defp audience(%Search.Ctx{purpose: :editor_reference, entry: :suggest, actor: actor})
       when actor in 1..@max_id do
    actor_scope(actor, :public)
  end

  defp audience(%Search.Ctx{
         purpose: :mention,
         entry: :suggest,
         actor: actor,
         mention_user_ids: ids
       })
       when actor in 1..@max_id and is_list(ids) do
    if Enum.all?(ids, &(&1 in 1..@max_id)) do
      actor_scope(actor, Enum.uniq(ids))
    else
      {:error, :capability_unavailable}
    end
  end

  defp audience(_), do: {:error, :capability_unavailable}

  defp actor_scope(actor, scope) do
    if Repo.exists?(from(user in User, where: user.id == ^actor)) do
      {:ok, scope}
    else
      {:error, :capability_unavailable}
    end
  end
end
