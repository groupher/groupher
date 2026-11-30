defmodule GroupherServer.CMS.Import.Entry do
  @moduledoc """
  Validates Import entry arguments before invoking the job and planning workflows.

      CMS facade -> argument validation -> Import job or planning workflow
  """

  alias GroupherServer.{Accounts, CMS}
  alias Accounts.Model.User
  alias CMS.DocTree.Workflows.Import
  alias CMS.ErrorCat
  alias CMS.Import.{DocValidator, Jobs, ServicePrincipal, Staging}
  alias CMS.Model.Community

  def preview(community, source_info, tree) do
    with {:ok, :pass} <- community_shape(community),
         {:ok, :pass} <- require_input(plain_map?(source_info), [:source_info]),
         {:ok, :pass} <- require_input(plain_map?(tree), [:source_tree]) do
      DocValidator.preview(community, source_info, tree)
    end
  end

  def start(community, actor, input) do
    with {:ok, :pass} <- actor_shape(actor),
         {:ok, :pass} <- community_shape(community),
         {:ok, :pass} <- start_input(input) do
      Jobs.create(community, actor, input)
    end
  end

  def get(community, job_ref, actor) do
    with {:ok, :pass} <- actor_shape(actor),
         {:ok, :pass} <- community_shape(community),
         {:ok, ref} <- cast_ref(job_ref) do
      Jobs.get(community, ref, actor)
    end
  end

  def stage(community, job_ref, principal, items) do
    with {:ok, ref} <- service_ref(principal, community, job_ref),
         {:ok, _refs} <- stage_input(items) do
      Staging.stage(community, ref, items)
    end
  end

  def apply(community, job_ref, principal) do
    with {:ok, ref} <- service_ref(principal, community, job_ref) do
      Import.apply(community, ref)
    end
  end

  def fail(community, job_ref, principal, code, message) do
    with {:ok, ref} <- service_ref(principal, community, job_ref),
         {:ok, :pass} <- require_input(utf8?(code), [:code]),
         {:ok, :pass} <- require_input(utf8?(message), [:message]) do
      Jobs.fail(community, ref, code, message)
    end
  end

  def cancel(community, job_ref, principal) do
    with {:ok, ref} <- service_ref(principal, community, job_ref) do
      Jobs.cancel(community, ref)
    end
  end

  defp service_ref(principal, community, job_ref) do
    with {:ok, _} <- ServicePrincipal.authorize_import(principal),
         {:ok, :pass} <- community_shape(community) do
      cast_ref(job_ref)
    end
  end

  defp actor_shape(%User{id: id}) when is_integer(id) and id > 0, do: {:ok, :pass}
  defp actor_shape(_), do: {:error, ErrorCat.import_actor_not_found()}

  defp community_shape(%Community{id: id}) when is_integer(id) and id > 0, do: {:ok, :pass}
  defp community_shape(_), do: {:error, ErrorCat.import_community_invalid()}

  defp cast_ref(uuid) when is_binary(uuid) and byte_size(uuid) == 36 do
    case Ecto.UUID.cast(uuid) do
      {:ok, _} = result -> result
      :error -> invalid([:job_ref])
    end
  end

  defp cast_ref(_), do: invalid([:job_ref])

  defp start_input(input) when is_map(input) and not is_struct(input) do
    with {:ok, :pass} <- require_input(bounded?(input[:preview_ref], 128), [:preview_ref]),
         {:ok, :pass} <- require_input(bounded?(input[:dataset_ref], 128), [:dataset_ref]),
         {:ok, :pass} <-
           require_input(plain_map?(input[:source_info]), [:source_info]),
         {:ok, :pass} <-
           require_input(plain_map?(input[:target_tree]), [:target_tree]),
         {:ok, :pass} <-
           require_input(bounded?(input[:target_revision], 2_000_000), [:target_revision]),
         {:ok, :pass} <-
           require_input(input[:documents] != [] and plain_maps?(input[:documents]), [:documents]) do
      require_input(plain_maps?(Map.get(input, :bad_smells, [])), [:bad_smells])
    end
  end

  defp start_input(_), do: invalid([:input])

  defp stage_input(items) when is_list(items) and length(items) in 1..4 do
    items
    |> Enum.with_index()
    |> Enum.reduce_while({:ok, MapSet.new()}, fn {item, index}, {:ok, refs} ->
      case stage_item(item, index, refs) do
        {:ok, ref} -> {:cont, {:ok, MapSet.put(refs, ref)}}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  defp stage_input(_) do
    {:error,
     ErrorCat.import_input_invalid(%{
       field: [:items],
       message: "BodyBag batch must contain between 1 and 4 items"
     })}
  end

  defp stage_item(item, index, refs) when is_map(item) do
    ref = value(item, :external_ref)
    path = [:items, index]

    with {:ok, :pass} <-
           require_input(
             utf8?(ref) and ref != "" and not MapSet.member?(refs, ref),
             path ++ [:external_ref]
           ),
         {:ok, :pass} <- stage_variant(item, path) do
      {:ok, ref}
    end
  end

  defp stage_item(_, index, _), do: invalid([:items, index])

  defp stage_variant(item, path) do
    case Enum.reject(
           Enum.map([:body_bag, :skipped, :failed], &{&1, value(item, &1)}),
           &is_nil(elem(&1, 1))
         ) do
      [{:body_bag, attrs}] when is_map(attrs) ->
        {:ok, :pass}

      [{:skipped, attrs}] when is_map(attrs) ->
        require_input(utf8?(value(attrs, :code)), path ++ [:skipped, :code])

      [{:failed, attrs}] when is_map(attrs) ->
        with {:ok, :pass} <- require_input(utf8?(value(attrs, :code)), path ++ [:failed, :code]),
             {:ok, :pass} <-
               require_input(utf8?(value(attrs, :message)), path ++ [:failed, :message]) do
          require_input(utf8?(value(attrs, :stage)), path ++ [:failed, :stage])
        end

      _ ->
        invalid(path)
    end
  end

  defp value(map, key), do: Map.get(map, Atom.to_string(key), Map.get(map, key))
  defp plain_map?(value), do: is_map(value) and not is_struct(value)
  defp plain_maps?([]), do: true
  defp plain_maps?([value | rest]), do: plain_map?(value) and plain_maps?(rest)
  defp plain_maps?(_), do: false
  defp utf8?(value), do: is_binary(value) and String.valid?(value)
  defp bounded?(value, max), do: utf8?(value) and String.length(value) in 1..max
  defp require_input(true, _), do: {:ok, :pass}
  defp require_input(false, path), do: invalid(path)
  defp invalid(path), do: {:error, ErrorCat.import_input_invalid(%{field: path})}
end
