defmodule GroupherServer.Activity do
  @moduledoc """
  Public boundary for durable Activity records and audit-log reads.

  Callers record domain activity or query community/article logs here without
  depending on Activity schemas, persistence, or workflow modules.

      domain / transport caller -> Activity -> Workflow / Query -> activity result
  """

  @doc """
  Delegates const_normalize_source/1 to the Context workflow owner.

  ## Examples

      iex> GroupherServer.Activity.const_normalize_source(...)
  """
  defdelegate const_normalize_source(arg1), to: GroupherServer.Activity.Workflow

  @doc """
  Checks whether a source belongs to the Activity vocabulary.

      pipeline runner -> Activity -> Activity workflow/const boundary

  ## Examples

      GroupherServer.Activity.const_valid_source?(:api)
  """
  defdelegate const_valid_source?(arg1), to: GroupherServer.Activity.Workflow

  @doc """
  Delegates export_community_logs/4 to the Context workflow owner.

  ## Examples

      iex> GroupherServer.Activity.export_community_logs(...)
  """
  defdelegate export_community_logs(arg1, arg2, arg3, arg4), to: GroupherServer.Activity.Workflow

  @doc """
  Delegates community_log_config/2 to the Context workflow owner.

  ## Examples

      iex> GroupherServer.Activity.community_log_config(...)
  """
  defdelegate community_log_config(arg1, arg2), to: GroupherServer.Activity.Workflow

  @doc """
  Delegates community_log_event/3 to the Context workflow owner.

  ## Examples

      iex> GroupherServer.Activity.community_log_event(...)
  """
  defdelegate community_log_event(arg1, arg2, arg3), to: GroupherServer.Activity.Workflow

  @doc """
  Delegates community_log_stats/3 to the Context workflow owner.

  ## Examples

      iex> GroupherServer.Activity.community_log_stats(...)
  """
  defdelegate community_log_stats(arg1, arg2, arg3), to: GroupherServer.Activity.Workflow

  @doc """
  Returns counts using the supplied Community Passport scope.

  ## Examples

      Activity.community_log_stats(community, actor, selection, passport_scope: scope)
  """
  defdelegate community_log_stats(community, actor, selection, opts),
    to: GroupherServer.Activity.Workflow

  @doc """
  Delegates list_article_logs/2 to the Context workflow owner.

  ## Examples

      iex> GroupherServer.Activity.list_article_logs(...)
  """
  defdelegate list_article_logs(arg1, arg2), to: GroupherServer.Activity.Workflow

  @doc """
  Delegates list_article_logs/3 to the Context workflow owner.

  ## Examples

      iex> GroupherServer.Activity.list_article_logs(...)
  """
  defdelegate list_article_logs(arg1, arg2, arg3), to: GroupherServer.Activity.Workflow

  @doc """
  Delegates list_community_logs/3 to the Context workflow owner.

  ## Examples

      iex> GroupherServer.Activity.list_community_logs(...)
  """
  defdelegate list_community_logs(arg1, arg2, arg3), to: GroupherServer.Activity.Workflow

  @doc """
  Delegates list_community_logs/4 to the Context workflow owner.

  ## Examples

      iex> GroupherServer.Activity.list_community_logs(...)
  """
  defdelegate list_community_logs(arg1, arg2, arg3, arg4), to: GroupherServer.Activity.Workflow

  @doc """
  Delegates list_community_logs/5 with an explicitly supplied Community Passport scope.

  The field-level GraphQL caller passes the scope that middleware already
  loaded and checked. This path validates and reuses that scope without loading
  Passport facts again.

  ## Examples

      Activity.list_community_logs(community, actor, selection, pagi, passport_scope: scope)
  """
  defdelegate list_community_logs(arg1, arg2, arg3, arg4, arg5),
    to: GroupherServer.Activity.Workflow

  @doc """
  Delegates log/2 to the Context workflow owner.

  ## Examples

      iex> GroupherServer.Activity.log(...)
  """
  defdelegate log(arg1, arg2), to: GroupherServer.Activity.Workflow

  @doc """
  Delegates log/3 to the Context workflow owner.

  ## Examples

      iex> GroupherServer.Activity.log(...)
  """
  defdelegate log(arg1, arg2, arg3), to: GroupherServer.Activity.Workflow

  @doc """
  在发布事务中按输入顺序追加 Doc 发布事件。调用方传入本次操作的标识和原始序号，
  保留跨事件的顺序。任一失败都应回滚整个发布事务。

  ## Examples

  发布协调器已经准备好事件列表、操作者和操作标识时，在现有事务中返回写入结果。

      GroupherServer.Activity.log_doc_publications_batch(activities, actor, operation_ref)

  成功返回 `{:ok, :pass}`，重复事件返回 `{:error, %{reason: :duplicate_event}}`。
  """
  defdelegate log_doc_publications_batch(entries, actor, operation_ref),
    to: GroupherServer.Activity.Doc,
    as: :log_publications_batch

  @doc """
  Appends one rejected Activity event through the narrow audit boundary.

  ## Examples

      Activity.log_rejection(article, :trashed,
        actor: actor,
        rejection_code: :forbidden,
        operation_ref: operation_ref
      )
  """
  @spec log_rejection(struct() | map(), atom(), keyword()) :: {:ok, struct()} | {:error, term()}
  def log_rejection(resource, action, opts) when is_list(opts) do
    cond do
      not Keyword.has_key?(opts, :actor) ->
        {:error, GroupherServer.Activity.ErrorCat.invalid_actor()}

      not Keyword.has_key?(opts, :rejection_code) ->
        {:error, GroupherServer.Activity.ErrorCat.invalid_payload()}

      not Keyword.has_key?(opts, :operation_ref) ->
        {:error, GroupherServer.Activity.ErrorCat.invalid_operation_ref()}

      true ->
        opts = opts |> Keyword.delete(:outcome) |> Keyword.put(:outcome, :denied)
        GroupherServer.Activity.Workflow.log(resource, action, opts)
    end
  end

  def log_rejection(_resource, _action, _opts) do
    {:error, GroupherServer.Activity.ErrorCat.invalid_payload()}
  end

  @doc """
  Delegates Activity.EventRef.derive/1 through the Activity Context boundary.

  ## Examples

      iex> GroupherServer.Activity.event_ref_derive(...)
  """
  defdelegate event_ref_derive(arg1), to: GroupherServer.Activity.EventRef, as: :derive

  @doc """
  Returns the stable Activity error for an invalid operation identity.

  ## Examples

      Activity.error_cat_invalid_operation_ref()
  """
  defdelegate error_cat_invalid_operation_ref(),
    to: GroupherServer.Activity.ErrorCat,
    as: :invalid_operation_ref
end
