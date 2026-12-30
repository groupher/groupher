defmodule GroupherServerWeb.Resolvers.Import do
  @moduledoc """
  从登录会话取得操作者，向 CMS 提交社区导入任务及来源管理操作。
  详情查询按计划版本和来源位置定位单项，由 CMS 复核当前权限。

      importJob -> Import.job -> CMS.doc_import_job -> ImportContract.projection
      docImportDifference -> Import.difference -> CMS.doc_import_difference
  """

  alias GroupherServer.CMS
  alias GroupherServerWeb.ImportContract

  def difference(_, %{community: community, job_id: id} = args, info) do
    input = Map.take(args, [:plan_revision, :target_key, :source_collection_key, :node_key])
    input = Map.put(input, :content_key, args[:content_key])

    case CMS.doc_import_difference(community, id, info.context.cur_user, input) do
      {:ok, difference} -> {:ok, difference}
      error -> result(error)
    end
  end

  def sources(_, %{community: community}, info) do
    case CMS.doc_import_sources(community, info.context.cur_user) do
      {:ok, sources} -> {:ok, Enum.map(sources, &source_projection/1)}
      error -> result(error)
    end
  end

  def check_source(_, args, info) do
    CMS.check_doc_import_source(args.community, info.context.cur_user, source_input(args))
    |> result()
  end

  def disconnect_source(_, args, info) do
    case CMS.disconnect_doc_import_source(
           args.community,
           info.context.cur_user,
           source_input(args)
         ) do
      {:ok, source} -> {:ok, source_projection(source)}
      error -> result(error)
    end
  end

  defp source_input(args) do
    %{source_id: args.connection_id, version: args.version, command_id: args.command_id}
  end

  defp source_projection(source) do
    mappings =
      Enum.map(source.mappings, fn mapping ->
        case mapping.synced_at do
          %DateTime{} = time -> %{mapping | synced_at: DateTime.to_iso8601(time)}
          _ -> mapping
        end
      end)

    %{
      connection_id: source.source_id,
      platform: source.platform,
      repo: source.repo,
      branch: source.branch,
      content_root: source.content_root,
      source_key: source.source_key,
      status: source.status,
      version: source.version,
      actions: source.actions,
      mappings: mappings
    }
  end

  def start(_, %{community: community, command_id: command_id, source: source}, info) do
    CMS.start_doc_import(community, info.context.cur_user, %{
      command_id: command_id,
      source: source
    })
    |> result()
  end

  def job(_, %{community: community, job_id: id}, info) do
    CMS.doc_import_job(community, id, info.context.cur_user) |> result()
  end

  def cancel(_, %{community: community, job_id: id}, info) do
    CMS.cancel_doc_import(community, id, info.context.cur_user) |> result()
  end

  def retry(_, %{community: community, job_id: id} = args, info) do
    CMS.retry_doc_import(
      community,
      id,
      info.context.cur_user,
      args.command_id,
      args.retry_generation
    )
    |> result()
  end

  def confirm(_, %{community: community, job_id: id} = args, info) do
    input = Map.take(args, [:plan_revision, :command_id, :decisions])
    CMS.confirm_doc_import(community, id, info.context.cur_user, input) |> result()
  end

  def select(_, %{community: community, job_id: id} = args, info) do
    input = Map.take(args, [:plan_revision, :targets, :decisions])
    CMS.select_doc_import_targets(community, id, info.context.cur_user, input) |> result()
  end

  defp result({:ok, job}), do: {:ok, ImportContract.projection(job)}

  defp result({:error, reason}) do
    {_, code, retryable} = ImportContract.error(reason)
    {:error, %{message: code, extensions: %{code: code, reasonCode: code, retryable: retryable}}}
  end
end
