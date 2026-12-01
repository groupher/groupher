defmodule GroupherServer.TestWeb.Query.CMS.ImportTest do
  @moduledoc "GraphQL acceptance for the Docs Dataset import service boundary."

  use GroupherServer.TestMate, async: false

  alias GroupherServer.{CMS, Repo}
  alias CMS.Artiment.BodyBag
  alias CMS.Import.DocValidator
  alias CMS.Import.Model.Job
  alias Job.{Body, Item}

  @stage """
  mutation StageDocImportBodies($community: String!, $jobRef: ID!, $items: [ImportBodyInput!]!) {
    stageDocImportBodies(community: $community, jobRef: $jobRef, items: $items) {
      jobRef
      status
    }
  }
  """

  @apply """
  mutation ApplyDocImport($community: String!, $jobRef: ID!) {
    applyDocImport(community: $community, jobRef: $jobRef) {
      jobRef
      status
      counts
    }
  }
  """

  @job """
  query ImportJob($community: String!, $jobRef: ID!) {
    importJob(community: $community, jobRef: $jobRef) {
      id
      status
    }
  }
  """

  test "stages and applies Bodies through the Import service profile" do
    {:ok, actor} = db_insert(:user)
    {community, job} = start_job!(actor)

    conn = service_conn(actor, "import")

    staged =
      gq_mutation(conn, @stage, %{
        "community" => community.slug,
        "jobRef" => job.job_ref,
        "items" => [body_input("docs/entry.md")]
      })

    assert staged["jobRef"] == job.job_ref
    assert staged["status"] == "READY"

    assert_staged_body!(job, "docs/entry.md")

    applied =
      gq_mutation(conn, @apply, %{"community" => community.slug, "jobRef" => job.job_ref})

    assert applied["status"] == "COMPLETED"
    assert applied["counts"]["pages"] == 1

    assert {:ok, %{status: :completed, counts: %{pages: 1}}} =
             CMS.get_doc_import_job(community, job.job_ref, actor)
  end

  test "rejects missing identity, missing scope and generic credentials precisely" do
    {:ok, actor} = db_insert(:user)
    {community, job} = start_job!(actor)

    variables = %{
      "community" => community.slug,
      "jobRef" => job.job_ref,
      "items" => [body_input("docs/entry.md")]
    }

    assert [%{"extensions" => %{"code" => 4031}} | _] =
             actor
             |> service_conn("import-no-scope")
             |> graphql(@stage, variables)
             |> Map.fetch!("errors")

    assert [%{"extensions" => %{"code" => 4018}} | _] =
             simu_conn(:user, actor) |> graphql(@stage, variables) |> Map.fetch!("errors")

    assert [%{"extensions" => %{"code" => 4585}} | _] =
             actor
             |> service_conn("enabled")
             |> graphql(@stage, variables)
             |> Map.fetch!("errors")
  end

  test "malformed job identifiers differ from missing jobs in GraphQL" do
    {:ok, actor} = db_insert(:user)
    {community, _job} = start_job!(actor)

    for {query, conn} <- [
          {@apply, service_conn(actor, "import")},
          {@job, simu_conn(:user, actor)}
        ],
        {ref, code} <- [{"invalid", 4587}, {Ecto.UUID.generate(), 4524}] do
      response =
        graphql(conn, query, %{"community" => community.slug, "jobRef" => ref})

      assert [%{"extensions" => %{"code" => ^code} = extensions} | _] = response["errors"]
      refute Map.has_key?(extensions, "reasonCode")
    end
  end

  test "rejects an illegal staging batch in GraphQL" do
    {:ok, actor} = db_insert(:user)
    {community, job} = start_job!(actor)

    oversized_batch = Enum.map(1..5, &body_input("docs/entry-#{&1}.md"))

    for items <- [[], oversized_batch] do
      response =
        actor
        |> service_conn("import")
        |> graphql(@stage, %{
          "community" => community.slug,
          "jobRef" => job.job_ref,
          "items" => items
        })

      assert [
               %{
                 "extensions" => %{"code" => 4587},
                 "message" => "BodyBag batch must contain between 1 and 4 items"
               }
             ] = response["errors"]
    end
  end

  defp assert_staged_body!(job, external_ref) do
    job_row = Repo.get_by!(Job, hash_id: job.job_ref)

    assert %{content_status: :ready, body_hash: body_hash} =
             Repo.get_by!(Item, job_id: job_row.id, external_ref: external_ref)

    assert body_hash == body_bag().body_hash

    assert %{body_bag: body_bag, body_size_bytes: size} =
             Repo.get_by!(Body, job_id: job_row.id, external_ref: external_ref)

    assert size > 0
    assert body_bag["html"] == "<p>Imported body</p>"
    assert body_bag["markdown"] == "Imported body"
  end

  defp service_conn(actor, profile) do
    simu_conn(:user, actor)
    |> Plug.Conn.put_req_header("x-groupher-test-service-auth", profile)
  end

  defp graphql(conn, query, variables) do
    conn
    |> post("/graphiql", query: query, variables: variables)
    |> json_response(200)
  end

  defp body_input(source_ref) do
    bag = body_bag()

    body_bag =
      bag
      |> camelize_map_key()
      |> Map.put("thumbnail", Jason.encode!(bag.thumbnail))

    %{"externalRef" => source_ref, "bodyBag" => body_bag}
  end

  defp start_job!(actor) do
    {:ok, community} = mock_community(actor)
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
    {community, job}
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

  defp body_bag do
    %{
      body_hash: String.duplicate("a", 64),
      digest: "Imported body",
      html: "<p>Imported body</p>",
      json: Jason.encode!([%{"children" => [%{"text" => "Imported body"}], "type" => "p"}]),
      markdown: "Imported body",
      plain_text: "Imported body",
      schema_version: BodyBag.schema_version(),
      thumbnail: %{version: 1, blocks: [%{type: "paragraph", text: "Imported body"}]},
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
