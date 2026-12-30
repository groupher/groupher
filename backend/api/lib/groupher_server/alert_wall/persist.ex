defmodule GroupherServer.AlertWall.Persist do
  @moduledoc """
  Writes AlertWall items, reports and wall actions in the caller's transaction.

      owner command -> AlertWall write -> caller commits once
  """

  import Ecto.Query

  alias GroupherServer.{AlertWall, Repo}
  alias AlertWall.Model.{Action, Item, UserReport}

  @report_types ~w(SPAM HARASSMENT ILLEGAL_CONTENT IMPERSONATION OTHER)

  @doc "Adds or updates one open Wall item and records an idempotent add action."
  @spec add_in_transaction(map(), Ecto.UUID.t()) :: {:ok, Item.t()} | {:error, term()}
  def add_in_transaction(attrs, operation_ref) when is_map(attrs) and is_binary(operation_ref) do
    with {:ok, item, _status} <- add_item_in_transaction(attrs, operation_ref, :lookup, :lookup) do
      {:ok, item}
    end
  end

  def add_in_transaction(_attrs, _operation_ref), do: {:error, AlertWall.ErrorCat.invalid_item()}

  defp add_item_in_transaction(attrs, operation_ref, selected_item, operation_status) do
    with {:ok, :pass} <- require_transaction(),
         {:ok, normalized} <- validate_item(attrs),
         digest <- digest(normalized),
         {:ok, :new} <- prior_add_action(operation_status, operation_ref, digest),
         {:ok, item, status} <- get_or_create_item(normalized, selected_item),
         {:ok, item} <- update_ai_opinion(item, normalized),
         {:ok, _action} <-
           record_action(
             item,
             :add,
             normalized.owner,
             nil,
             operation_ref,
             digest,
             item_result(item)
           ) do
      {:ok, item, status}
    else
      {:ok, %Item{} = item} -> {:ok, item, :existing}
      {:error, _reason} = error -> error
    end
  end

  defp prior_add_action(:new_receipt, _operation_ref, _digest), do: {:ok, :new}

  defp prior_add_action(:lookup, operation_ref, digest) do
    prior_action(:add, operation_ref, digest)
  end

  @doc "Resolves an item while preserving its history."
  @spec resolve_in_transaction(pos_integer(), String.t(), Ecto.UUID.t(), struct() | nil) ::
          {:ok, Item.t()} | {:error, term()}
  def resolve_in_transaction(item_id, resolution, operation_ref, actor)
      when is_integer(item_id) and is_binary(resolution) and is_binary(operation_ref) do
    transition(item_id, :resolve, resolution, operation_ref, actor)
  end

  @doc "Resolves an item only when its stored version matches the expected version."
  @spec resolve_in_transaction(
          pos_integer(),
          String.t(),
          Ecto.UUID.t(),
          struct() | nil,
          pos_integer()
        ) ::
          {:ok, Item.t()} | {:error, term()}
  def resolve_in_transaction(item_id, resolution, operation_ref, actor, expected_version)
      when is_integer(item_id) and is_binary(resolution) and is_binary(operation_ref) and
             is_integer(expected_version) and expected_version > 0 do
    transition(item_id, :resolve, resolution, operation_ref, actor, :human, expected_version)
  end

  @doc "Supersedes an item whose owner says its subject is no longer current."
  @spec supersede_in_transaction(pos_integer(), Ecto.UUID.t(), atom()) ::
          {:ok, Item.t()} | {:error, term()}
  def supersede_in_transaction(item_id, operation_ref, source)
      when is_integer(item_id) and is_binary(operation_ref) and source in [:cms, :accounts] do
    transition(item_id, :supersede, "superseded", operation_ref, nil, source)
  end

  @doc "Creates one report attached to the item for the reported public content."
  @spec submit_report_in_transaction(map(), Ecto.UUID.t()) ::
          {:ok, UserReport.t()} | {:error, term()}
  def submit_report_in_transaction(attrs, operation_ref)
      when is_map(attrs) and is_binary(operation_ref) do
    with {:ok, :pass} <- require_transaction(),
         {:ok, normalized} <- validate_report(attrs, operation_ref),
         {:ok, report} <- prior_report(normalized),
         {:ok, report} <-
           submit_new_report(report, normalized, operation_ref) do
      {:ok, report}
    else
      {:error, _reason} = error -> error
    end
  end

  def submit_report_in_transaction(_attrs, _operation_ref) do
    {:error, AlertWall.ErrorCat.invalid_report()}
  end

  @doc "Writes a report for the operation reference of a newly claimed command receipt."
  def submit_new_receipt_report_in_transaction(attrs, operation_ref)
      when is_map(attrs) and is_binary(operation_ref) do
    with {:ok, :pass} <- require_transaction(),
         {:ok, normalized} <- validate_report(attrs, operation_ref) do
      write_new_report(normalized, operation_ref, :new_receipt)
    end
  end

  @doc "Withdraws one reporter-owned report and returns every affected item id."
  @spec withdraw_report_in_transaction(pos_integer(), pos_integer()) ::
          {:ok, %{report: UserReport.t(), item_ids: [pos_integer()]}} | {:error, term()}
  def withdraw_report_in_transaction(report_id, reporter_id)
      when is_integer(report_id) and is_integer(reporter_id) do
    with {:ok, :pass} <- require_transaction(),
         %Item{id: item_id} <- lock_report_item(report_id),
         %UserReport{item_id: ^item_id} = report <- lock_report(report_id),
         true <- report.reporter_id == reporter_id,
         {:ok, updated} <- withdraw_report(report) do
      {:ok, %{report: updated, item_ids: [item_id]}}
    else
      nil -> {:error, AlertWall.ErrorCat.report_not_found()}
      false -> {:error, AlertWall.ErrorCat.invalid_report()}
      {:error, _reason} = error -> error
      _ -> {:error, AlertWall.ErrorCat.invalid_report()}
    end
  end

  def withdraw_report_in_transaction(_report_id, _reporter_id) do
    {:error, AlertWall.ErrorCat.invalid_report()}
  end

  @doc "Counts reports that are unresolved and still apply to one item."
  @spec active_report_count(pos_integer()) :: non_neg_integer()
  def active_report_count(item_id) when is_integer(item_id) do
    Repo.one(
      from(report in UserReport,
        where:
          report.item_id == ^item_id and is_nil(report.withdrawn_at) and
            is_nil(report.outdated_at) and is_nil(report.resolved_at),
        select: count(report.id)
      )
    ) || 0
  end

  def active_report_count(_item_id), do: 0

  @doc "Counts distinct active reporters for one Wall item and observed public version."
  def active_reporter_count(item_id, observed_version)
      when is_integer(item_id) and is_integer(observed_version) and observed_version > 0 do
    Repo.one(
      from(report in UserReport,
        where:
          report.item_id == ^item_id and report.observed_version == ^observed_version and
            is_nil(report.withdrawn_at) and is_nil(report.outdated_at) and
            is_nil(report.resolved_at),
        select: count(report.reporter_id, :distinct)
      )
    ) || 0
  end

  def active_reporter_count(_item_id, _observed_version), do: 0

  @doc "Replaces one open item's complete AI opinion without creating an absent item."
  @spec replace_ai_opinion_in_transaction(map()) :: {:ok, Item.t() | :absent} | {:error, term()}
  def replace_ai_opinion_in_transaction(attrs) when is_map(attrs) do
    with {:ok, :pass} <- require_transaction(),
         {:ok, normalized} <- validate_item(attrs) do
      case Repo.one(lock(current_item_query(normalized))) do
        %Item{} = item -> update_ai_opinion(item, normalized)
        nil -> {:ok, :absent}
      end
    end
  end

  def replace_ai_opinion_in_transaction(_attrs) do
    {:error, AlertWall.ErrorCat.invalid_item()}
  end

  @doc "Resolves an item because its CMS-owned automated suspicion was cleared."
  @spec resolve_from_cms_in_transaction(pos_integer(), String.t(), Ecto.UUID.t()) ::
          {:ok, Item.t()} | {:error, term()}
  def resolve_from_cms_in_transaction(item_id, resolution, operation_ref)
      when is_integer(item_id) and is_binary(resolution) and is_binary(operation_ref) do
    transition(item_id, :resolve, resolution, operation_ref, nil, :cms)
  end

  def resolve_from_cms_in_transaction(_item_id, _resolution, _operation_ref) do
    {:error, AlertWall.ErrorCat.invalid_item()}
  end

  @doc "Ends open CMS items for content that was just changed by its owner."
  @spec mark_content_changed_in_transaction(atom(), String.t(), Ecto.UUID.t()) ::
          {:ok, :pass} | {:error, term()}
  def mark_content_changed_in_transaction(target_type, target_id, operation_ref)
      when target_type in [:article, :comment] and is_binary(target_id) and
             is_binary(operation_ref) do
    with {:ok, :pass} <- require_transaction(),
         items <- deleted_target_items(target_type, target_id),
         {:ok, :pass} <- supersede_items(items, operation_ref) do
      {:ok, :pass}
    end
  end

  def mark_content_changed_in_transaction(_target_type, _target_id, _operation_ref) do
    {:error, AlertWall.ErrorCat.invalid_item()}
  end

  @doc "批量锁定文章及其作用域告警，逐项执行原有内容变更动作。"
  def mark_articles_changed_batch_in_transaction(ids, operation_ref)
      when is_list(ids) and is_binary(operation_ref) do
    with {:ok, :pass} <- require_transaction(),
         true <- Enum.all?(ids, &(Ecto.UUID.cast(&1) == {:ok, &1})) do
      items = open_article_items(ids)
      supersede_items(items, operation_ref)
    else
      false -> {:error, AlertWall.ErrorCat.invalid_item()}
      {:error, _} = error -> error
    end
  end

  def mark_articles_changed_batch_in_transaction(_, _) do
    {:error, AlertWall.ErrorCat.invalid_item()}
  end

  @doc "Supersedes open items for a target being permanently deleted."
  def mark_target_deleted_in_transaction(target_type, target_id, operation_ref)
      when target_type in [:article, :comment] and is_binary(target_id) and
             is_binary(operation_ref) do
    with {:ok, :pass} <- require_transaction(),
         items <- deleted_target_items(target_type, target_id),
         {:ok, :pass} <- supersede_deleted_targets(items, operation_ref) do
      {:ok, :pass}
    end
  end

  def mark_target_deleted_in_transaction(_target_type, _target_id, _operation_ref) do
    {:error, AlertWall.ErrorCat.invalid_item()}
  end

  @doc "Supersedes open CMS items across permanently deleted Articles."
  def mark_articles_deleted_in_transaction([], operation_ref) when is_binary(operation_ref) do
    require_transaction()
  end

  def mark_articles_deleted_in_transaction(article_ids, operation_ref)
      when is_list(article_ids) and is_binary(operation_ref) do
    with {:ok, :pass} <- require_transaction() do
      items = open_article_items(article_ids)
      supersede_deleted_targets(items, operation_ref)
    end
  end

  def mark_articles_deleted_in_transaction(_article_ids, _operation_ref) do
    {:error, AlertWall.ErrorCat.invalid_item()}
  end

  @doc "Ends open account items when their target account is removed."
  def mark_account_target_deleted_in_transaction(:user, target_id, operation_ref)
      when is_binary(target_id) and is_binary(operation_ref) do
    with {:ok, :pass} <- require_transaction(),
         items <- deleted_account_target_items(target_id),
         {:ok, :pass} <- supersede_deleted_targets(items, operation_ref, :accounts) do
      {:ok, :pass}
    end
  end

  def mark_account_target_deleted_in_transaction(_target_type, _target_id, _operation_ref) do
    {:error, AlertWall.ErrorCat.invalid_item()}
  end

  defp deleted_account_target_items(target_id) do
    Repo.all(
      from(item in Item,
        where:
          item.owner == :accounts and item.target_type == :user and item.target_id == ^target_id and
            item.status == :open,
        order_by: [asc: item.id],
        lock: "FOR UPDATE"
      )
    )
  end

  defp open_article_items([]), do: []

  defp open_article_items(article_ids) do
    from(item in Item,
      where:
        item.owner == :cms and item.target_type == :article and item.status == :open and
          fragment("split_part(?, ':', 1) COLLATE \"C\"", item.target_id) in ^article_ids,
      order_by: [
        asc: fragment("split_part(?, ':', 1) COLLATE \"C\"", item.target_id),
        asc: item.id
      ],
      lock: "FOR UPDATE"
    )
    |> Repo.all()
  end

  defp deleted_target_items(target_type, target_id) do
    query =
      from(item in Item,
        where:
          item.owner == :cms and item.target_type == ^target_type and
            item.status == :open,
        order_by: [asc: item.id],
        lock: "FOR UPDATE"
      )

    query =
      if target_type == :article do
        where(
          query,
          [item],
          item.target_id == ^target_id or
            fragment("? LIKE ?", item.target_id, ^(target_id <> ":%"))
        )
      else
        where(query, [item], item.target_id == ^target_id)
      end

    Repo.all(query)
  end

  @doc "Resolves the open item for one CMS target and scope, including report-only items."
  @spec resolve_target_in_transaction(map(), String.t(), Ecto.UUID.t()) ::
          {:ok, :pass} | {:error, term()}
  def resolve_target_in_transaction(%{owner: :cms} = target, resolution, operation_ref)
      when is_binary(resolution) and is_binary(operation_ref) do
    with {:ok, :pass} <- require_transaction(),
         {:ok, normalized} <- validate_item(Map.put(target, :ai_source_ref, nil)),
         items <- Repo.all(lock(current_item_query(normalized))),
         {:ok, :pass} <- resolve_items(items, resolution, operation_ref) do
      {:ok, :pass}
    end
  end

  def resolve_target_in_transaction(_target, _resolution, _operation_ref) do
    {:error, AlertWall.ErrorCat.invalid_item()}
  end

  defp transition(
         item_id,
         action,
         resolution,
         operation_ref,
         actor,
         source \\ :human,
         expected_version \\ nil
       ) do
    with {:ok, :pass} <- require_transaction(),
         %Item{} = item <- lock_item(item_id),
         digest <-
           digest(%{
             item_id: item_id,
             action: action,
             resolution: resolution,
             expected_version: expected_version
           }),
         {:ok, :new} <- prior_action(action, operation_ref, digest),
         {:ok, :pass} <- validate_transition(item, action, expected_version),
         {:ok, updated} <- update_item_status(item, action, resolution),
         {:ok, :pass} <- update_report_status(updated, action, resolution),
         {:ok, _record} <-
           record_action(
             updated,
             action,
             source,
             actor,
             operation_ref,
             digest,
             item_result(updated)
           ) do
      {:ok, updated}
    else
      {:ok, %Item{} = item} -> {:ok, item}
      nil -> {:error, AlertWall.ErrorCat.item_not_found()}
      {:error, _reason} = error -> error
    end
  end

  defp validate_transition(%Item{status: :open, version: version}, :resolve, nil)
       when is_integer(version) do
    {:ok, :pass}
  end

  defp validate_transition(%Item{status: :open, version: expected}, :resolve, expected) do
    {:ok, :pass}
  end

  defp validate_transition(%Item{status: :open}, :supersede, _expected_version) do
    {:ok, :pass}
  end

  defp validate_transition(_item, _action, _expected_version) do
    {:error, AlertWall.ErrorCat.invalid_item()}
  end

  defp update_item_status(%Item{} = item, :resolve, resolution) do
    if item.status == :open do
      item
      |> Item.changeset(%{
        status: :resolved,
        resolved_at: DateTime.utc_now(:second),
        resolution: resolution,
        version: item.version + 1
      })
      |> Repo.update()
    else
      {:error, AlertWall.ErrorCat.invalid_item()}
    end
  end

  defp update_item_status(%Item{} = item, :supersede, _resolution) do
    if item.status == :open do
      item
      |> Item.changeset(%{status: :superseded, version: item.version + 1})
      |> Repo.update()
    else
      {:error, AlertWall.ErrorCat.invalid_item()}
    end
  end

  defp update_report_status(%Item{} = item, :resolve, resolution) do
    now = DateTime.utc_now(:second)

    Repo.update_all(
      from(report in UserReport,
        where: report.item_id == ^item.id and is_nil(report.resolved_at)
      ),
      set: [resolved_at: now, resolution: resolution, updated_at: now]
    )

    {:ok, :pass}
  end

  defp update_report_status(%Item{} = item, :supersede, _resolution) do
    now = DateTime.utc_now(:second)

    Repo.update_all(
      from(report in UserReport,
        where: report.item_id == ^item.id and is_nil(report.outdated_at)
      ),
      set: [outdated_at: now, updated_at: now]
    )

    {:ok, :pass}
  end

  defp get_or_create_item(attrs, :lookup) do
    query = current_item_query(attrs)
    get_or_create_item(attrs, Repo.one(query))
  end

  defp get_or_create_item(_attrs, %Item{} = item), do: {:ok, item, :existing}

  defp get_or_create_item(attrs, nil) do
    item_attrs =
      attrs
      |> Map.take([
        :owner,
        :target_type,
        :target_id,
        :community_id,
        :ai_source_ref,
        :sus_notes,
        :summary
      ])
      |> Map.merge(%{status: :open, version: 1, opened_at: DateTime.utc_now(:second)})

    case Repo.insert(Item.changeset(%Item{}, item_attrs), on_conflict: :nothing) do
      {:ok, %Item{id: id} = item} when not is_nil(id) ->
        {:ok, item, :created}

      {:ok, _item} ->
        case Repo.one(current_item_query(attrs)) do
          %Item{} = item -> {:ok, item, :existing}
          nil -> {:error, AlertWall.ErrorCat.invalid_item()}
        end

      {:error, _reason} = error ->
        error
    end
  end

  defp current_item_query(attrs) do
    query =
      from(item in Item,
        where:
          item.owner == ^attrs.owner and item.target_type == ^attrs.target_type and
            item.target_id == ^attrs.target_id and
            item.status == :open,
        lock: "FOR UPDATE"
      )

    if is_nil(attrs.community_id) do
      where(query, [item], is_nil(item.community_id))
    else
      where(query, [item], item.community_id == ^attrs.community_id)
    end
  end

  defp update_ai_opinion(item, %{ai_source_ref: nil}), do: {:ok, item}

  defp update_ai_opinion(%Item{ai_source_ref: source} = item, %{ai_source_ref: source} = attrs) do
    if item.sus_notes == attrs.sus_notes and item.summary == attrs.summary do
      {:ok, item}
    else
      {:error, AlertWall.ErrorCat.operation_conflict()}
    end
  end

  defp update_ai_opinion(%Item{} = item, attrs) do
    item
    |> Item.changeset(%{
      ai_source_ref: attrs.ai_source_ref,
      sus_notes: attrs.sus_notes,
      summary: attrs.summary,
      version: item.version + 1
    })
    |> Repo.update()
  end

  defp validate_item(attrs) do
    required = [:owner, :target_type, :target_id]
    notes = Map.get(attrs, :sus_notes, [])
    summary = Map.get(attrs, :summary, "")
    source_ref = Map.get(attrs, :ai_source_ref)

    cond do
      Enum.any?(required, &(not Map.has_key?(attrs, &1))) ->
        {:error, AlertWall.ErrorCat.invalid_item()}

      attrs.owner not in [:cms, :accounts] or
          attrs.target_type not in [:article, :comment, :user] ->
        {:error, AlertWall.ErrorCat.invalid_item()}

      (attrs.owner == :cms and attrs.target_type == :user) or
          (attrs.owner == :accounts and attrs.target_type != :user) ->
        {:error, AlertWall.ErrorCat.invalid_item()}

      not is_binary(attrs.target_id) or attrs.target_id == "" ->
        {:error, AlertWall.ErrorCat.invalid_item()}

      not is_list(notes) or not is_binary(summary) or
          (not is_nil(source_ref) and not match?({:ok, _}, Ecto.UUID.cast(source_ref))) ->
        {:error, AlertWall.ErrorCat.invalid_item()}

      is_nil(source_ref) and notes != [] ->
        {:error, AlertWall.ErrorCat.invalid_item()}

      true ->
        {:ok,
         Map.merge(%{community_id: nil, ai_source_ref: nil, sus_notes: [], summary: ""}, attrs)}
    end
  end

  defp prior_action(action, operation_ref, digest) do
    case Repo.get_by(Action, action: action, operation_ref: operation_ref) do
      %Action{request_digest: ^digest, result: %{"item_id" => item_id}} ->
        case Repo.get(Item, item_id) do
          %Item{} = item -> {:ok, item}
          nil -> {:error, AlertWall.ErrorCat.item_not_found()}
        end

      %Action{} ->
        {:error, AlertWall.ErrorCat.operation_conflict()}

      nil ->
        {:ok, :new}
    end
  end

  defp record_action(item, action, source, actor, operation_ref, digest, result) do
    Repo.insert(
      Action.changeset(%Action{}, %{
        item_id: item.id,
        action: action,
        source: source,
        actor_id: actor && actor.id,
        operation_ref: operation_ref,
        request_digest: digest,
        result: result
      })
    )
  end

  defp validate_report(attrs, operation_ref) do
    required = [:reporter_id, :owner, :target_type, :target_id, :report_type]

    cond do
      Enum.any?(required, &(not Map.has_key?(attrs, &1))) ->
        {:error, AlertWall.ErrorCat.invalid_report()}

      attrs.owner not in [:cms, :accounts] or
        attrs.target_type not in [:article, :comment, :user] or
          attrs.report_type not in @report_types ->
        {:error, AlertWall.ErrorCat.invalid_report()}

      (attrs.owner == :cms and attrs.target_type == :user) or
          (attrs.owner == :accounts and attrs.target_type != :user) ->
        {:error, AlertWall.ErrorCat.invalid_report()}

      not is_integer(attrs.reporter_id) or not is_binary(attrs.target_id) or
        attrs.target_id == "" or
          (not is_nil(Map.get(attrs, :details)) and not is_binary(attrs.details)) ->
        {:error, AlertWall.ErrorCat.invalid_report()}

      attrs.owner == :cms and
          (not is_integer(Map.get(attrs, :observed_version)) or attrs.observed_version < 1) ->
        {:error, AlertWall.ErrorCat.invalid_report()}

      true ->
        {:ok,
         attrs
         |> Map.put(:operation_ref, operation_ref)
         |> Map.put_new(:community_id, nil)
         |> Map.put_new(:details, "")}
    end
  end

  defp prior_report(%{operation_ref: operation_ref} = attrs) do
    case Repo.get_by(UserReport, operation_ref: operation_ref) do
      %UserReport{} = report ->
        if report_matches?(report, attrs) do
          {:ok, report}
        else
          {:error, AlertWall.ErrorCat.operation_conflict()}
        end

      nil ->
        {:ok, nil}
    end
  end

  defp submit_new_report(%UserReport{} = report, _attrs, _operation_ref), do: {:ok, report}

  defp submit_new_report(nil, attrs, operation_ref) do
    with {:ok, report, _item_status} <- write_new_report(attrs, operation_ref, :lookup) do
      {:ok, report}
    end
  end

  defp write_new_report(attrs, operation_ref, operation_status) do
    with {:ok, {decision_community_id, selected_item}} <- report_item_scope(attrs),
         {:ok, item, item_status} <-
           add_item_in_transaction(
             %{
               owner: attrs.owner,
               target_type: attrs.target_type,
               target_id: attrs.target_id,
               community_id: decision_community_id,
               ai_source_ref: nil,
               sus_notes: [],
               summary: ""
             },
             operation_ref,
             selected_item,
             operation_status
           ),
         {:ok, report} <-
           Repo.insert(
             UserReport.changeset(%UserReport{}, %{
               item_id: item.id,
               reporter_id: attrs.reporter_id,
               owner: attrs.owner,
               target_type: attrs.target_type,
               target_id: attrs.target_id,
               observed_version: Map.get(attrs, :observed_version),
               community_id: report_community_id(attrs),
               report_type: attrs.report_type,
               details: attrs.details,
               operation_ref: operation_ref
             }),
             mode: :savepoint
           ) do
      {:ok, report, item_status}
    end
  end

  defp report_item_scope(%{target_type: :comment} = attrs) do
    open_items =
      Item
      |> where(
        [item],
        item.owner == ^attrs.owner and item.target_type == :comment and
          item.target_id == ^attrs.target_id and item.status == :open
      )
      |> order_by([item], asc: item.id)
      |> lock("FOR UPDATE")
      |> Repo.all()

    case Enum.find(open_items, &is_nil(&1.community_id)) do
      %Item{} = item ->
        {:ok, {nil, item}}

      nil ->
        case {attrs.community_id, open_items} do
          {nil, [%Item{} = item | _]} ->
            case Repo.update(
                   Item.changeset(item, %{community_id: nil, version: item.version + 1})
                 ) do
              {:ok, item} -> {:ok, {nil, item}}
              {:error, _reason} = error -> error
            end

          {community_id, _} ->
            {:ok, {community_id, Enum.find(open_items, &(&1.community_id == community_id))}}
        end
    end
  end

  defp report_item_scope(attrs), do: {:ok, {attrs.community_id, :lookup}}

  defp report_matches?(report, attrs) do
    report.reporter_id == attrs.reporter_id and report.owner == attrs.owner and
      report.target_type == attrs.target_type and report.target_id == attrs.target_id and
      report.community_id == report_community_id(attrs) and
      report.observed_version == Map.get(attrs, :observed_version) and
      report.report_type == attrs.report_type and report.details == attrs.details
  end

  defp report_community_id(attrs) do
    case Map.get(attrs, :reported_in_community_id) do
      id when is_integer(id) -> id
      _ -> attrs.community_id
    end
  end

  defp lock_report(report_id) do
    Repo.one(from(report in UserReport, where: report.id == ^report_id, lock: "FOR UPDATE"))
  end

  defp withdraw_report(%UserReport{withdrawn_at: withdrawn_at} = report)
       when not is_nil(withdrawn_at) do
    {:ok, report}
  end

  defp withdraw_report(%UserReport{} = report) do
    report
    |> UserReport.changeset(%{withdrawn_at: DateTime.utc_now(:second)})
    |> Repo.update()
  end

  defp lock_report_item(report_id) do
    Repo.one(
      from(item in Item,
        join: report in UserReport,
        on: report.item_id == item.id,
        where: report.id == ^report_id,
        lock: fragment("FOR UPDATE OF ?", item)
      )
    )
  end

  defp supersede_items(items, operation_ref) do
    Enum.reduce_while(items, {:ok, :pass}, fn item, {:ok, :pass} ->
      item_operation_ref = item_operation_ref(operation_ref, item.id)

      case transition(item.id, :supersede, "superseded", item_operation_ref, nil, :cms) do
        {:ok, _item} -> {:cont, {:ok, :pass}}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
  end

  defp supersede_deleted_targets(items, operation_ref, source \\ :cms) do
    Enum.reduce_while(items, {:ok, :pass}, fn item, {:ok, :pass} ->
      item_operation_ref = item_operation_ref(operation_ref, item.id)

      request_digest =
        digest(%{item_id: item.id, action: :supersede, reason: :target_deleted})

      with {:ok, :new} <- prior_action(:supersede, item_operation_ref, request_digest),
           {:ok, updated} <-
             item
             |> Item.changeset(%{
               status: :superseded,
               target_deleted_at: DateTime.utc_now(:second),
               version: item.version + 1
             })
             |> Repo.update(),
           {:ok, :pass} <- update_report_status(updated, :supersede, "target_deleted"),
           {:ok, _action} <-
             record_action(
               updated,
               :supersede,
               source,
               nil,
               item_operation_ref,
               request_digest,
               item_result(updated)
             ) do
        {:cont, {:ok, :pass}}
      else
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
  end

  defp resolve_items(items, resolution, operation_ref) do
    Enum.reduce_while(items, {:ok, :pass}, fn item, {:ok, :pass} ->
      item_operation_ref = item_operation_ref(operation_ref, item.id)

      case transition(item.id, :resolve, resolution, item_operation_ref, nil, :cms) do
        {:ok, _item} -> {:cont, {:ok, :pass}}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
  end

  defp item_operation_ref(operation_ref, item_id) do
    digest = :crypto.hash(:sha256, "#{operation_ref}:#{item_id}")
    <<uuid::binary-size(16), _rest::binary>> = digest
    Ecto.UUID.load!(uuid)
  end

  defp lock_item(item_id) do
    Repo.one(from(item in Item, where: item.id == ^item_id, lock: "FOR UPDATE"))
  end

  defp lock(query), do: Ecto.Query.lock(query, "FOR UPDATE")

  defp require_transaction do
    if Repo.in_transaction?() do
      {:ok, :pass}
    else
      {:error, AlertWall.ErrorCat.requires_transaction()}
    end
  end

  defp item_result(%Item{id: item_id}), do: %{"item_id" => item_id}

  defp digest(value) do
    value
    |> canonical()
    |> Jason.encode!()
    |> then(&:crypto.hash(:sha256, &1))
    |> Base.encode16(case: :lower)
  end

  defp canonical(%_{} = value), do: value |> Map.from_struct() |> canonical()

  defp canonical(value) when is_map(value) do
    Map.new(value, fn {key, item} -> {to_string(key), canonical(item)} end)
  end

  defp canonical(value) when is_list(value), do: Enum.map(value, &canonical/1)
  defp canonical(value) when is_atom(value), do: Atom.to_string(value)
  defp canonical(value), do: value
end
