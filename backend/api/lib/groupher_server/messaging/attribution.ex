defmodule GroupherServer.Messaging.Attribution do
  @moduledoc """
  MSG1.1 候选合同。调用方按收件人、原范围和规范发生聚合当前证据。
  每份依据以 {来源, 实例} 标识。历史由同一 Notice 的上次裁决提供。
  待查、渠道资格、站内确认与阅读分别计算，持久化和可靠交接由后续批次实现。

      CMS / Subs -> Notice + Reason -> Attribution -> 展示、待查、邮件资格与摘要差量
  """

  @priority [:mention, :reply, :comment, :subscription]

  @doc "缺少触发范围时暂缓。明确无范围和共享发布分别用 :none 和 :shared。"
  def notice_key(_, :unknown, _), do: {:ok, :pending}

  def notice_key(recipient, scope, occurrence)
      when not is_nil(recipient) and not is_nil(scope) and not is_nil(occurrence) do
    {:ok, {recipient, scope, occurrence}}
  end

  def notice_key(_, _, _), do: {:error, :missing_identity}

  @doc "仅接受 CMS 确认的连续用户关系。位置、版本及访问路径留在 CMS。"
  def mention_identity(%{
        source: source,
        target: {:user, user},
        author: author,
        mention_instance: mention_instance,
        scope: scope,
        occurrence: occurrence,
        confirmed: true
      })
      when source in [:post, :blog, :changelog, :doc, :comment] and
             not is_nil(author) and author != user and not is_nil(mention_instance) do
    case notice_key(user, scope, occurrence) do
      {:ok, :pending} -> {:ok, :pending}
      {:ok, key} -> {:ok, {key, {:mention, mention_instance}}}
      {:error, reason} -> {:error, reason}
    end
  end

  def mention_identity(%{confirmed: :unknown}), do: {:ok, :pending}
  def mention_identity(%{confirmed: _}), do: {:ok, :excluded}
  def mention_identity(_), do: {:error, :invalid_evidence}

  @doc """
  以完整证据重算同一发生。保留已撤销的角色证明，先按发生时角色裁决，再核验资格。
  未知角色用 authorized: :unknown 占位，确定缺席时移除占位。
  渠道证明为发生时与当前的连续启用代次，关闭用 nil。
  """
  def decide(reasons, history, access, accepted?)
      when is_map(reasons) and access in [:visible, :hidden, :withdrawn] and is_boolean(accepted?) do
    withdrawn = history.withdrawn or access == :withdrawn

    active =
      reasons
      |> prefer_reply()
      |> Map.reject(fn {_, reason} -> reason.revoked or withdrawn end)

    eligible = Map.filter(active, fn {_, reason} -> reason.authorized == true end)

    inbox =
      Map.filter(eligible, fn {key, reason} ->
        MapSet.member?(history.confirmed, key) or enabled?(reason.inbox)
      end)

    kind =
      Enum.find(@priority, fn kind ->
        Enum.any?(inbox, fn {{source, _}, _} -> source == kind end)
      end)

    waiting = pending?(active, kind, history)
    shape = target_shape(kind, waiting, access, history.shape)

    display =
      if access == :visible and not waiting and not is_nil(kind), do: {shape, stream(kind), kind}

    confirmed =
      if display,
        do: MapSet.union(history.confirmed, MapSet.new(Map.keys(inbox))),
        else: history.confirmed

    email =
      access == :visible and not accepted? and
        Enum.any?(eligible, fn {_, reason} -> enabled?(reason.email) end)

    previous = contribution(history.display, history.read)
    current = contribution(display, history.read)

    {:ok,
     %{
       history
       | shape: shape,
         withdrawn: withdrawn,
         display: display,
         confirmed: confirmed,
         pending: waiting,
         email: email,
         delta: Map.merge(previous, current, fn _, old, new -> new - old end)
     }}
  end

  def decide(_, _, _, _), do: {:error, :invalid_evidence}

  defp prefer_reply(reasons) do
    if Enum.any?(reasons, fn {{kind, _}, _} -> kind == :reply end) do
      Map.reject(reasons, fn {{kind, _}, _} -> kind == :comment end)
    else
      reasons
    end
  end

  defp enabled?({generation, generation}) when not is_nil(generation), do: true
  defp enabled?(_), do: false

  defp pending?(active, kind, history) do
    higher = Enum.take_while(@priority, &(&1 != kind))

    Enum.any?(active, fn {{source, _} = key, reason} ->
      possible = enabled?(reason.inbox) or MapSet.member?(history.confirmed, key)

      reason.authorized == :unknown and possible and source in higher and
        not (history.shape == :single and kind == :subscription and source in [:reply, :comment])
    end)
  end

  defp target_shape(nil, _, _, previous), do: previous
  defp target_shape(_, true, _, previous), do: previous

  defp target_shape(kind, false, :visible, previous) when kind in [:reply, :comment] do
    previous || :group
  end

  defp target_shape(_, false, :visible, _), do: :single
  defp target_shape(_, _, _, previous), do: previous

  defp stream(:mention), do: :mention
  defp stream(_), do: :notification

  defp contribution(display, read) do
    case {display, read} do
      {{:single, stream, _}, false} -> Map.put(%{mention: 0, notification: 0}, stream, 1)
      _ -> %{mention: 0, notification: 0}
    end
  end
end
