defmodule GroupherServerWeb.Resolvers.Import do
  @moduledoc """
  Thin GraphQL boundary for community-scoped GitHub Docs imports.

      Dashboard Node -> GraphQL resolver -> Validator / Jobs / Staging / Workflow

  Resolvers adapt names and auth context only. Source parsing belongs to Node;
  target validation and transactional persistence belong to Phoenix.

  See `docs/import/import-architecture.md`.
  """

  alias GroupherServer.{Accounts, CMS}
  alias Accounts.Model.User

  alias CMS.Gate.Decision
  alias CMS.Model.Community

  @doc "Checks whether the current caller can import Docs into the resolved Community."
  def can_import_docs(
        _root,
        %{community: %Community{} = community},
        %{context: %{cur_user: %User{} = user}}
      ) do
    case CMS.check_resource_access(user, :import_docs, community) do
      {:ok, _canonical_community} -> {:ok, true}
      {:error, %Decision{allowed: false}} -> {:ok, false}
      {:error, reason} -> {:error, reason}
    end
  end

  @doc "Returns read-only target planning for a bounded SourceTree."
  def preview_target(
        _root,
        %{community: %Community{} = community, source_info: source_info, tree: tree},
        _info
      ) do
    GroupherServer.CMS.preview_doc_import(
      community,
      stringify_keys(source_info),
      tree
    )
  end

  @doc "Creates or resumes the ImportJob for one confirmed Preview intent."
  def start(
        _root,
        %{
          bad_smells: bad_smells,
          community: %Community{} = community,
          dataset_ref: dataset_ref,
          documents: documents,
          preview_ref: preview_ref,
          source_info: source_info,
          target_revision: target_revision,
          target_tree: target_tree
        },
        %{context: %{cur_user: %User{} = user}}
      ) do
    CMS.start_doc_import(community, user, %{
      bad_smells: bad_smells,
      dataset_ref: dataset_ref,
      documents: Enum.map(documents, &stringify_keys/1),
      preview_ref: preview_ref,
      source_info: stringify_keys(source_info),
      target_revision: target_revision,
      target_tree: target_tree
    })
  end

  @doc "Returns the current public Job projection."
  def job(
        _root,
        %{community: %Community{} = community, job_ref: job_ref},
        %{context: %{cur_user: %User{} = user}}
      ) do
    CMS.get_doc_import_job(community, job_ref, user)
  end

  @doc "Applies a ready Job through the atomic Import Workflow."
  def apply(_root, %{community: %Community{} = community, job_ref: job_ref}, info) do
    with {:ok, principal} <- service_principal(info) do
      CMS.apply_doc_import(community, job_ref, principal)
    end
  end

  @doc "Stages one bounded batch of BodyBags or terminal per-item outcomes."
  def stage(
        _root,
        %{community: %Community{} = community, job_ref: job_ref, items: items},
        info
      ) do
    with {:ok, principal} <- service_principal(info) do
      CMS.stage_doc_import_bodies(
        community,
        job_ref,
        principal,
        Enum.map(items, &stringify_keys/1)
      )
    end
  end

  @doc "Records a workflow-level terminal failure on an unfinished Job."
  def fail(
        _root,
        %{community: %Community{} = community, job_ref: job_ref, code: code, message: message},
        info
      ) do
    with {:ok, principal} <- service_principal(info) do
      CMS.fail_doc_import(community, job_ref, principal, code, message)
    end
  end

  @doc "Cancels an unfinished Job and discards its staged BodyBags."
  def cancel(_root, %{community: %Community{} = community, job_ref: job_ref}, info) do
    with {:ok, principal} <- service_principal(info) do
      CMS.cancel_doc_import(community, job_ref, principal)
    end
  end

  defp service_principal(%{context: %{service_actor: actor}}) do
    CMS.build_import_service_principal(actor)
  end

  defp service_principal(_info), do: CMS.build_import_service_principal(nil)

  defp stringify_keys(map) do
    Map.new(map, fn {key, value} ->
      value = if is_map(value), do: stringify_keys(value), else: value
      {to_string(key), value}
    end)
  end
end
