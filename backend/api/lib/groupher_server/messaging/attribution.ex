defmodule GroupherServer.Messaging.Attribution do
  @moduledoc """
  MSG1.1 候选合同。调用方按收件人、原范围和规范发生聚合当前证据。
  每份依据以 {来源, 实例} 标识。历史由同一 Notice 的上次裁决提供。
  待查、渠道资格、站内确认与阅读分别计算，持久化和可靠交接由后续批次实现。

      CMS / Subs -> Notice + Reason -> Attribution -> 展示、待查、邮件资格与摘要差量
  """

  @priority [:mention, :reply, :comment, :ticket, :subscription]

  @doc "任一身份未知时暂缓。明确无范围和共享发布分别用 :none 和 :shared。"
  def notice_key(recipient, scope, occurrence) do
    parts = [recipient, scope, occurrence]

    cond do
      nil in parts -> {:error, :missing_identity}
      not Enum.all?(parts, &identity?/1) -> {:error, :invalid_identity}
      :unknown in parts -> {:ok, :pending}
      true -> {:ok, {recipient, scope, occurrence}}
    end
  end

  defp identity?(value) when is_integer(value), do: value > 0
  defp identity?(value) when is_binary(value), do: String.trim(value) != ""
  defp identity?(value), do: is_atom(value) and value not in [nil, true, false]

  @doc "消费 CMS 确认的引用种类和连续关系。评论另需父级、绑定和评论的授权结论。"
  def mention_identity(%{confirmed: :unknown}), do: {:ok, :pending}
  def mention_identity(%{confirmed: false}), do: {:ok, :excluded}

  def mention_identity(
        %{
          source: source,
          target: {type, target},
          reference_type: reference_type,
          author: author,
          mention_instance: instance,
          scope: scope,
          occurrence: occurrence,
          confirmed: true
        } = evidence
      )
      when source in [:post, :blog, :changelog, :doc, :comment, :ticket] and
             type in [:post, :blog, :changelog, :doc, :comment, :user, :url, :ticket] and
             reference_type in [:inline_mention, :link] do
    cond do
      not identity?(author) or not identity?(instance) -> {:error, :invalid_evidence}
      not identity?(target) or not identity?(scope) -> {:error, :invalid_evidence}
      is_nil(occurrence) -> {:error, :missing_identity}
      not identity?(occurrence) -> {:error, :invalid_identity}
      source == :ticket or type != :user or reference_type == :link -> {:ok, :excluded}
      author == :unknown or instance == :unknown -> {:ok, :pending}
      source == :comment and evidence[:parent_access] == :unknown -> {:ok, :pending}
      source == :comment and evidence[:parent_access] == :denied -> {:ok, :excluded}
      source == :comment and evidence[:parent_access] != :allowed -> {:error, :invalid_evidence}
      author == target -> {:ok, :excluded}
      true -> mention_key(target, scope, occurrence, instance)
    end
  end

  def mention_identity(_), do: {:error, :invalid_evidence}

  defp mention_key(user, scope, occurrence, instance) do
    case notice_key(user, scope, occurrence) do
      {:ok, :pending} -> {:ok, :pending}
      {:ok, key} -> {:ok, {key, {:mention, instance}}}
      {:error, reason} -> {:error, reason}
    end
  end

  @doc """
  以完整证据重算同一发生。保留已撤销的角色证明，先按发生时角色裁决，再核验资格。
  Reply 存在性用 role: :unknown 或 :proven 表示，确定缺席时移除占位。
  authorized 表示依据资格，独立于角色存在性。
  渠道证明为发生时与当前的连续启用代次，关闭用 nil。
  """
  def decide(reasons, history, access, accepted?)
      when is_map(reasons) and access in [:visible, :hidden, :withdrawn] and is_boolean(accepted?) do
    if Enum.all?(reasons, &valid_reason?/1) do
      decide_verified(reasons, history, access, accepted?)
    else
      {:error, :invalid_evidence}
    end
  end

  def decide(_, _, _, _), do: {:error, :invalid_evidence}

  defp valid_reason?(
         {{reason_type, instance},
          %{role: role, authorized: authorized, revoked: revoked, inbox: inbox, email: email}}
       ) do
    reason_type in @priority and identity?(instance) and instance != :unknown and
      role in [:unknown, :proven] and authorized in [true, false, :unknown] and
      is_boolean(revoked) and valid_channel?(inbox) and valid_channel?(email)
  end

  defp valid_reason?(_), do: false

  defp valid_channel?(nil), do: true

  defp valid_channel?({original, current}) do
    Enum.all?([original, current], fn generation ->
      is_nil(generation) or (is_integer(generation) and generation > 0)
    end)
  end

  defp valid_channel?(_), do: false

  defp decide_verified(reasons, history, access, accepted?) do
    withdrawn = history.withdrawn or access == :withdrawn

    active = Map.reject(reasons, fn {_, reason} -> reason.revoked or withdrawn end)
    {active, unresolved} = resolve_roles(reasons, active)

    eligible =
      Map.filter(active, fn {key, reason} ->
        reason.authorized == true and not Map.has_key?(unresolved, key)
      end)

    inbox =
      Map.filter(eligible, fn {key, reason} ->
        MapSet.member?(history.confirmed, key) or enabled?(reason.inbox)
      end)

    reason_type =
      Enum.find(@priority, fn reason_type ->
        Enum.any?(inbox, fn {{source, _}, _} -> source == reason_type end)
      end)

    waiting = pending?(unresolved, reason_type, history)

    email_pending =
      not accepted? and Enum.any?(unresolved, fn {_, reason} -> enabled?(reason.email) end)

    shape = target_shape(reason_type, waiting, access, history.shape)

    display =
      if access == :visible and not waiting and not is_nil(reason_type),
        do: {shape, stream(reason_type), reason_type}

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
         pending: waiting or email_pending,
         inbox_pending: waiting,
         email_pending: email_pending,
         email: email,
         delta: Map.merge(previous, current, fn _, old, new -> new - old end)
     }}
  end

  # 未知 Reply 可能排除 Comment，即使 Reply 自身两个渠道均已关闭。
  # 已证 Reply 即使撤销仍保留角色证明，只有确定缺席才允许 Comment。
  defp resolve_roles(reasons, active) do
    replies = Map.filter(reasons, fn {{reason_type, _}, _} -> reason_type == :reply end)

    unknown =
      Map.filter(active, fn {_, reason} ->
        reason.authorized == :unknown or (reason.role == :unknown and reason.authorized != false)
      end)

    if map_size(replies) == 0 do
      {active, unknown}
    else
      {comments, remaining} =
        Map.split_with(active, fn {{reason_type, _}, _} -> reason_type == :comment end)

      proven = Enum.any?(replies, fn {_, reason} -> reason.role == :proven end)

      disputed =
        if proven do
          %{}
        else
          Map.reject(comments, fn {_, reason} -> reason.authorized == false end)
        end

      {remaining, Map.merge(Map.take(unknown, Map.keys(remaining)), disputed)}
    end
  end

  defp enabled?({generation, generation}) when not is_nil(generation), do: true
  defp enabled?(_), do: false

  defp pending?(unresolved, reason_type, history) do
    higher = Enum.take_while(@priority, &(&1 != reason_type))

    Enum.any?(unresolved, fn {{source, _} = key, reason} ->
      possible = enabled?(reason.inbox) or MapSet.member?(history.confirmed, key)

      possible and source in higher and
        not (history.shape == :single and reason_type == :subscription and
               source in [:reply, :comment])
    end)
  end

  defp target_shape(nil, _, _, previous), do: previous
  defp target_shape(_, true, _, previous), do: previous

  defp target_shape(reason_type, false, :visible, previous)
       when reason_type in [:reply, :comment] do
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
