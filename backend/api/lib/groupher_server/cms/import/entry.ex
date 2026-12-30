defmodule GroupherServer.CMS.Import.Entry do
  @moduledoc """
  校验登录用户与服务回调的输入，分离任务操作和 Worker 执行权限。

      用户命令或服务回调 -> 校验身份和参数 -> 任务、尝试或计划入口
  """

  alias GroupherServer.{Accounts, CMS}
  alias Accounts.Model.User
  alias CMS.Import.{Archives, Attempts, Jobs, Plans, ServicePrincipal, Targets}
  alias CMS.Model.Community

  def start(community, actor, %{command_id: command_id, source: source} = input)
      when map_size(input) == 2 do
    with {:ok, :pass} <- user_scope(community, actor),
         {:ok, command_id} <- uuid(command_id),
         {:ok, source} <- source(source) do
      Jobs.create(community, actor, command_id, source)
    end
  end

  def start(_, _, _), do: {:error, :import_input_invalid}

  def get(community, job_id, actor) do
    with {:ok, :pass} <- user_scope(community, actor),
         {:ok, id} <- uuid(job_id) do
      Jobs.get(community, id, actor)
    end
  end

  def cancel(community, job_id, actor) do
    with {:ok, :pass} <- user_scope(community, actor),
         {:ok, id} <- uuid(job_id) do
      Jobs.cancel(community, id, actor)
    end
  end

  def retry(community, job_id, actor, command_id, generation) do
    with {:ok, :pass} <- user_scope(community, actor),
         {:ok, id} <- uuid(job_id),
         {:ok, command} <- uuid(command_id),
         true <- is_binary(generation) and Regex.match?(~r/\A[0-9a-f]{64}\z/, generation) do
      Jobs.retry(community, id, actor, command, generation)
    else
      false -> {:error, :import_input_invalid}
      {:error, _} = error -> error
    end
  end

  def select_targets(community, job_id, actor, targets) do
    with {:ok, :pass} <- user_scope(community, actor),
         {:ok, id} <- uuid(job_id),
         {:ok, targets} <- Targets.validate(targets) do
      Jobs.select_targets(community, id, actor, targets)
    end
  end

  def register_archive(principal, input) do
    with {:ok, _} <- ServicePrincipal.authorize_import(principal) do
      Archives.register(input)
    end
  end

  def plan(principal, %{job_id: id, plan_revision: revision} = input)
      when map_size(input) == 2 and is_integer(revision) and revision > 0 do
    with {:ok, principal} <- ServicePrincipal.authorize_import(principal),
         {:ok, id} <- uuid(id) do
      Plans.read(principal, id, revision)
    end
  end

  def plan(_, _), do: {:error, :import_input_invalid}

  def claim(principal, input), do: callback(principal, input, :claim)
  def complete(principal, input), do: callback(principal, input, :complete)
  def fail(principal, input), do: callback(principal, input, :fail)

  defp callback(principal, input, operation) do
    with {:ok, principal} <- ServicePrincipal.authorize_import(principal),
         {:ok, key} <- Attempts.validate(input, operation) do
      Attempts.receive_callback(principal, key, operation)
    end
  end

  defp user_scope(%Community{id: c}, %User{id: a})
       when is_integer(c) and c > 0 and is_integer(a) and a > 0 do
    {:ok, :pass}
  end

  defp user_scope(_, _), do: {:error, :import_input_invalid}

  defp uuid(id) when is_binary(id) and byte_size(id) == 36 do
    case Ecto.UUID.cast(id) do
      {:ok, uuid} -> {:ok, uuid}
      :error -> {:error, :import_input_invalid}
    end
  end

  defp uuid(_), do: {:error, :import_input_invalid}

  def source(%{platform: platform, repo: repo, branch: branch, content_root: root} = input)
      when platform in ["github", :github] and map_size(input) == 4 and
             is_binary(repo) and is_binary(branch) and is_binary(root) do
    with true <- byte_size(repo) <= 256 and byte_size(branch) <= 255 and byte_size(root) <= 512,
         true <- Regex.match?(~r/\A[A-Za-z0-9-]+\/[A-Za-z0-9_.-]+\z/, repo),
         true <- Regex.match?(~r/\A[A-Za-z0-9_\/-][A-Za-z0-9_.\/-]*\z/, branch),
         true <- safe_path?(branch),
         true <- root == "." or safe_path?(root) do
      {:ok,
       %{platform: "github", repo: String.downcase(repo), branch: branch, content_root: root}}
    else
      _ -> {:error, :import_input_invalid}
    end
  end

  def source(%{platform: "archive", source_key: key, artifact_ref: ref} = input)
      when map_size(input) == 3 do
    Archives.source(key, ref)
  end

  def source(_), do: {:error, :import_input_invalid}

  defp safe_path?(value) do
    String.valid?(value) and not String.contains?(value, ["\\", <<0>>]) and
      Enum.all?(String.split(value, "/"), &(&1 not in ["", ".", ".."]))
  end
end
