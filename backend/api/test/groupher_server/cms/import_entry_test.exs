defmodule GroupherServer.CMS.ImportEntryTest do
  @moduledoc "Verifies the CMS Import root entry points and typed service principal boundary."

  use GroupherServer.TestMate, async: false

  alias GroupherServer.CMS
  alias CMS.Artiment.BodyBag
  alias CMS.Import.DocValidator
  alias CMS.Import.Model.Job
  alias CMS.Import.Model.Job.Body
  alias CMS.Import.ServicePrincipal

  test "root import entry points keep user and service identity separate" do
    {:ok, actor} = db_insert(:user)
    {:ok, community} = db_insert(:community)
    grant_import(actor, community)

    documents = [document("docs/entry.md", "/entry")]
    preview = preview!(community, documents)

    input = %{
      bad_smells: [],
      dataset_ref: "dset_#{System.unique_integer([:positive])}",
      documents: confirm_overwrites(documents, preview),
      preview_ref: "prv_#{System.unique_integer([:positive])}",
      source_info: source_info(),
      target_revision: preview.target_revision,
      target_tree: preview.target_tree
    }

    assert {:ok, job} = CMS.start_doc_import(community, actor, input)
    assert {:ok, %{job_ref: job_ref}} = CMS.get_doc_import_job(community, job.job_ref, actor)
    assert job_ref == job.job_ref

    assert {:error, %{reason: :import_job_not_found}} =
             CMS.get_doc_import_job(community, Ecto.UUID.generate(), actor)

    assert {:error, %{reason: :import_actor_not_found}} =
             CMS.start_doc_import(community, nil, input)

    assert {:error, %{reason: :import_actor_not_found}} =
             CMS.get_doc_import_job(community, job.job_ref, nil)

    assert {:error, %{reason: :import_service_principal_invalid}} =
             CMS.build_import_service_principal(%{})

    assert {:error, %{reason: :import_service_principal_invalid}} =
             CMS.stage_doc_import_bodies(community, job.job_ref, %{}, [])

    assert {:error, %{reason: :import_service_principal_invalid}} =
             CMS.fail_doc_import(community, job.job_ref, %{}, "failed", "message")

    assert {:error, %{reason: :import_service_principal_invalid}} =
             CMS.cancel_doc_import(community, job.job_ref, %{})

    assert {:error, %{reason: :import_service_principal_invalid}} =
             CMS.apply_doc_import(community, job.job_ref, %{})

    assert {:ok, %ServicePrincipal{} = principal} =
             CMS.build_import_service_principal(service_claims())

    assert {:ok, %{status: :ready} = staged} =
             CMS.stage_doc_import_bodies(community, job.job_ref, principal, [
               %{external_ref: "docs/entry.md", body_bag: body_bag("Imported body", "a")}
             ])

    assert staged.status == :ready

    assert {:ok, %ServicePrincipal{} = wrong_audience} =
             CMS.build_import_service_principal(service_claims(audience: "other-api"))

    assert {:ok, %ServicePrincipal{} = wrong_scope} =
             CMS.build_import_service_principal(
               service_claims(scopes: MapSet.new(["other:write"]))
             )

    assert {:error, %{reason: :import_service_principal_invalid}} =
             CMS.stage_doc_import_bodies(community, job.job_ref, wrong_audience, [])

    assert {:error, %{reason: :import_service_principal_invalid}} =
             CMS.stage_doc_import_bodies(community, job.job_ref, wrong_scope, [])

    assert {:error, %{reason: :import_service_principal_invalid}} =
             CMS.stage_doc_import_bodies(
               community,
               job.job_ref,
               %ServicePrincipal{principal | audience: "other-api"},
               []
             )

    assert {:error, %{details: details}} =
             CMS.stage_doc_import_bodies(community, job.job_ref, principal, [])

    assert details =~ "between 1 and 4"
  end

  test "a service principal still needs a credential-shaped map" do
    assert {:error, %{reason: :import_service_principal_invalid}} =
             CMS.build_import_service_principal(%{
               audience: "phoenix:import-api",
               scopes: ["import:write"],
               subject: "service:test",
               token_id: "token"
             })
  end

  test "service entries reject user actors and complete apply, fail and cancel" do
    {:ok, actor} = db_insert(:user)
    principal = principal!()

    {community, job} = start_job!(actor, "docs/apply.md", "/apply")

    assert {:error, %{reason: :import_service_principal_invalid}} =
             CMS.stage_doc_import_bodies(community, job.job_ref, actor, [])

    assert {:error, %{reason: :import_service_principal_invalid}} =
             CMS.apply_doc_import(community, job.job_ref, actor)

    assert {:error, %{reason: :import_service_principal_invalid}} =
             CMS.fail_doc_import(community, job.job_ref, actor, "failed", "failure")

    assert {:error, %{reason: :import_service_principal_invalid}} =
             CMS.cancel_doc_import(community, job.job_ref, actor)

    wrong_audience = %ServicePrincipal{principal | audience: "other-api"}
    wrong_scope = %ServicePrincipal{principal | scopes: MapSet.new(["other:write"])}

    assert {:error, %{reason: :import_service_principal_invalid}} =
             CMS.stage_doc_import_bodies(community, job.job_ref, wrong_audience, [])

    assert {:error, %{reason: :import_service_principal_invalid}} =
             CMS.apply_doc_import(community, job.job_ref, wrong_scope)

    assert {:error, %{reason: :import_service_principal_invalid}} =
             CMS.fail_doc_import(community, job.job_ref, wrong_audience, "failed", "failure")

    assert {:error, %{reason: :import_service_principal_invalid}} =
             CMS.cancel_doc_import(community, job.job_ref, wrong_scope)

    assert {:ok, %{status: :ready}} =
             CMS.stage_doc_import_bodies(community, job.job_ref, principal, [
               body_item("docs/apply.md")
             ])

    assert {:ok, result} = CMS.apply_doc_import(community, job.job_ref, principal)
    assert result.counts.pages == 1

    {community, job} = start_job!(actor, "docs/fail.md", "/fail")

    assert {:ok, %{status: :ready}} =
             CMS.stage_doc_import_bodies(community, job.job_ref, principal, [
               body_item("docs/fail.md")
             ])

    assert {:ok, %{status: :failed, error_code: "import_failed", error_message: "failure"}} =
             CMS.fail_doc_import(community, job.job_ref, principal, "import_failed", "failure")

    {community, job} = start_job!(actor, "docs/cancel.md", "/cancel")

    assert {:ok, %{status: :ready}} =
             CMS.stage_doc_import_bodies(community, job.job_ref, principal, [
               body_item("docs/cancel.md")
             ])

    job_row = Repo.get_by!(Job, hash_id: job.job_ref)
    assert %Body{} = Repo.get_by(Body, job_id: job_row.id, external_ref: "docs/cancel.md")

    assert {:ok, %{status: :cancelled}} =
             CMS.cancel_doc_import(community, job.job_ref, principal)

    assert Repo.get_by(Body, job_id: job_row.id) == nil
  end

  defp start_job!(actor, source_ref, route) do
    {:ok, community} = mock_community(actor)
    grant_import(actor, community)

    documents = [document(source_ref, route)]
    preview = preview!(community, documents)

    input = %{
      bad_smells: [],
      dataset_ref: "dset_#{System.unique_integer([:positive])}",
      documents: confirm_overwrites(documents, preview),
      preview_ref: "prv_#{System.unique_integer([:positive])}",
      source_info: source_info(),
      target_revision: preview.target_revision,
      target_tree: preview.target_tree
    }

    assert {:ok, job} = CMS.start_doc_import(community, actor, input)
    {community, job}
  end

  defp principal! do
    assert {:ok, %ServicePrincipal{} = principal} =
             CMS.build_import_service_principal(service_claims())

    principal
  end

  defp body_item(source_ref) do
    %{external_ref: source_ref, body_bag: body_bag("Imported body", "a")}
  end

  defp grant_import(actor, community) do
    _conn =
      simu_conn(:user, actor,
        passport: %{
          global: %{is_root: false, permissions: %{}},
          communities: %{community.slug => %{permissions: %{"doc.import" => true}}},
          community_permissions: %{}
        }
      )
  end

  defp preview!(community, documents) do
    assert {:ok, preview} = DocValidator.preview(community, source_info(), source_tree(documents))
    preview
  end

  defp confirm_overwrites(documents, preview) do
    pages = DocValidator.page_targets(preview.target_tree)

    Enum.map(documents, fn document ->
      confirmed = pages[document["source_ref"]]["disposition"] == "overwrite"
      Map.put(document, "overwrite_confirmed", confirmed)
    end)
  end

  defp service_claims(overrides \\ []) do
    %{
      audience: "phoenix:import-api",
      scopes: MapSet.new(["import:write"]),
      subject: "service:test",
      token_id: "token-#{System.unique_integer([:positive])}"
    }
    |> Map.merge(Map.new(overrides))
  end

  defp source_info do
    %{
      "branch" => "main",
      "commit" => String.duplicate("c", 40),
      "config_paths" => [],
      "content_root" => "docs",
      "framework" => "vitepress",
      "repo" => "acme/docs",
      "repo_url" => "https://github.com/acme/docs"
    }
  end

  defp body_bag(text, hash_seed) do
    %{
      body_hash: String.duplicate(hash_seed, 64),
      digest: text,
      html: "<p>#{text}</p>",
      json: Jason.encode!([%{"children" => [%{"text" => text}], "type" => "p"}]),
      markdown: text,
      plain_text: text,
      schema_version: BodyBag.schema_version(),
      thumbnail: %{version: 1, blocks: [%{type: "paragraph", text: text}]},
      toc: []
    }
  end

  defp source_tree(documents) do
    pages =
      Enum.map(documents, fn document ->
        %{
          "type" => "page",
          "route" => document["route"],
          "sourceId" => document["source_ref"],
          "sourcePath" => document["source_path"],
          "title" => document["title"]
        }
      end)

    %{
      "navigation" => [
        %{
          "pages" => pages,
          "type" => "scope",
          "sourceId" => "guide",
          "title" => "Guide"
        }
      ],
      "schemaVersion" => 2,
      "source" => %{"configPaths" => [], "framework" => "vitepress", "root" => "docs"}
    }
  end

  defp document(source_ref, route) do
    %{
      "content_hash" => "source-md-v1:" <> String.duplicate("a", 64),
      "route" => route,
      "size_bytes" => 32,
      "source_path" => source_ref,
      "source_ref" => source_ref,
      "title" => source_ref |> Path.basename() |> Path.rootname() |> String.capitalize()
    }
  end
end
