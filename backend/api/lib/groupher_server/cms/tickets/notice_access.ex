defmodule GroupherServer.CMS.Tickets.NoticeAccess do
  @moduledoc """
  只在隔离装配中重验本人已保存的 Ticket 来源和原角色。

      首次事件 -> 受信命令和公开范围 -> 原参与依据 -> 本人站内展示
  """

  if Application.compile_env(:groupher_server, :env) == :test do
    import Ecto.Query
    alias GroupherServer.{Accounts, CMS, EventHub, Repo}
    alias Accounts.Model.User
    alias CMS.Model.{BindingInstance, Community, CommunityLifecycle}
    alias CMS.Tickets.{NoticeAuthority, NoticeFact}

    @doc "按原业务键批量核实事件和当前资格。任何缺失证据拒绝整批。"
    def visible(recipient, rows) when is_integer(recipient) and length(rows) <= 500 do
      with true <- NoticeFact.enabled?() and Repo.in_transaction?(),
           %User{} = viewer <- Repo.get(User, recipient),
           {:ok, sources} <- originals(rows, recipient),
           {:ok, scopes, proofs} <- scopes(sources),
           {:ok, ids} <- NoticeAuthority.current_many(sources, scopes, viewer) do
        {:ok, ids, proofs}
      else
        _ -> {:error, :unavailable}
      end
    end

    defp originals(rows, recipient) do
      keys =
        for %{scope: {"binding", scope}, occurrence: {"ticket", ref}, group: {nil, nil, nil}} =
              row <-
              rows,
            [action, id] <- [String.split(ref, ":")],
            row.reason_ref == ref and scope > 0 do
          {Jason.encode!([scope, action, id, recipient]), row}
        end

      refs = Enum.map(keys, &elem(&1, 0))
      registry = NoticeFact.registry!()

      records =
        Repo.all(
          from(e in EventHub.Model.Event,
            where:
              e.type == "ticket_noticed" and e.payload_version == 1 and e.business_key in ^refs
          )
        )
        |> Map.new(&{&1.business_key, &1})

      if length(keys) == length(rows) and map_size(records) == length(keys) do
        Enum.reduce_while(keys, {:ok, []}, fn {key, row}, {:ok, acc} ->
          with {:ok, event} <- EventHub.verify_source(registry, Map.fetch!(records, key)),
               data = event.payload,
               true <- data.actor_id == row.actor_id and data.sequence == row.sequence,
               true <- event.meta.suboperation_ref == "#{data.scope_ref}:#{recipient}",
               true <- DateTime.compare(event.meta.occurred_at, row.occurred_at) == :eq do
            {:cont, {:ok, [{row.notice_id, event} | acc]}}
          else
            _ -> {:halt, {:error, :unavailable}}
          end
        end)
      else
        {:error, :unavailable}
      end
    end

    defp scopes(sources) do
      ids = Enum.uniq(Enum.map(sources, fn {_, event} -> event.payload.scope_ref end))

      instances =
        Repo.all(
          from(i in BindingInstance,
            join: c in Community,
            on: c.id == i.community_id and c.ref == i.community_ref,
            join: lifecycle in CommunityLifecycle,
            on: lifecycle.community_id == c.id,
            where: i.id in ^ids,
            select: {i, c, lifecycle.version}
          )
        )

      by_id = Map.new(instances, fn {i, c, _} -> {i.id, {i, c}} end)
      versions = Map.new(instances, fn {_, c, version} -> {c.id, version} end)

      with true <- map_size(by_id) == length(ids),
           {:ok, :current} <- CMS.Articles.CoAuthors.Query.verify_community_versions(versions),
           true <-
             Enum.all?(sources, fn {_, event} ->
               {instance, _} = Map.fetch!(by_id, event.payload.scope_ref)

               instance.article_id == event.payload.ticket_ref and
                 instance.community_ref == event.payload.community_ref
             end) do
        proofs =
          Map.new(sources, fn {id, event} ->
            {_, c} = Map.fetch!(by_id, event.payload.scope_ref)
            {id, %{to_string(c.id) => Map.fetch!(versions, c.id)}}
          end)

        {:ok, by_id, proofs}
      else
        _ -> {:error, :unavailable}
      end
    end
  else
    def visible(_, _), do: {:error, :unavailable}
  end
end
