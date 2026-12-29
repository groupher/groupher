defmodule GroupherServerWeb.WidgetInstallationsTest do
  use GroupherServer.TestMate, async: false

  alias GroupherServer.{Accounts, CMS}
  alias Accounts.Profiles.BrowserSessions
  alias CMS.Model.CommunityWidgetEvent

  @fields "publicId enabled allowedOrigins"
  @settings "query($community: String!) { widgetInstallation(community: $community) { #{@fields} } }"
  @save """
  mutation($community: String!, $origins: [String!]!, $enabled: Boolean!) {
    saveWidgetInstallation(community: $community, allowedOrigins: $origins, enabled: $enabled) {
      #{@fields}
    }
  }
  """
  @rotate """
  mutation($community: String!, $id: String!) {
    rotateWidgetInstallation(community: $community, publicId: $id) { #{@fields} }
  }
  """

  setup do
    {community, _, _, lord} = mock_article(:post)
    {:ok, session} = BrowserSessions.create(lord)
    %{community: community, session: session}
  end

  test "Dash saves, rotates, disables and re-enables one auditable installation", ctx do
    assert %{"data" => %{"widgetInstallation" => nil}} = browser(ctx, @settings)

    origins = %{
      "origins" => ["https://Docs.Example.org:443/", "https://docs.example.org"],
      "enabled" => true
    }

    data = browser(ctx, @save, origins)["data"]["saveWidgetInstallation"]

    assert %{
             "publicId" => old_id,
             "allowedOrigins" => ["https://docs.example.org"],
             "enabled" => true
           } = data

    assert CMS.valid_widget_public_id?(old_id)
    assert browser(ctx, @save, origins)["data"]["saveWidgetInstallation"] == data
    assert browser(ctx, @settings)["data"]["widgetInstallation"] == data

    assert {:ok, %{community: community}} =
             CMS.resolve_widget_installation(old_id, "https://docs.example.org")

    assert community.id == ctx.community.id

    assert {:error, :widget_unavailable} =
             CMS.resolve_widget_installation(old_id, "https://other.example.org")

    id = browser(ctx, @rotate, %{"id" => old_id})["data"]["rotateWidgetInstallation"]["publicId"]
    assert CMS.valid_widget_public_id?(id) and id != old_id

    assert {:error, :widget_unavailable} =
             CMS.resolve_widget_installation(old_id, "https://docs.example.org")

    assert %{"errors" => [_]} = browser(ctx, @rotate, %{"id" => old_id})

    assert %{"enabled" => false} =
             browser(ctx, @save, %{origins | "enabled" => false})["data"][
               "saveWidgetInstallation"
             ]

    assert {:error, :widget_unavailable} =
             CMS.resolve_widget_installation(id, "https://docs.example.org")

    browser(ctx, @save, origins)

    assert {:ok, %{id: widget_id}} =
             CMS.resolve_widget_installation(id, "https://docs.example.org")

    changes =
      Repo.all(
        from(e in CommunityWidgetEvent,
          where: e.widget_id == ^widget_id,
          order_by: e.id,
          select: e.changes
        )
      )

    assert [
             %{
               "created" => true,
               "public_id" => ^old_id,
               "enabled" => true,
               "allowed_origins" => ["https://docs.example.org"]
             },
             %{"public_id" => ^id},
             %{"enabled" => false},
             %{"enabled" => true}
           ] = changes
  end

  test "an active installation cannot expose an archived community", ctx do
    origins = %{"origins" => ["https://docs.example.org"], "enabled" => true}
    id = browser(ctx, @save, origins)["data"]["saveWidgetInstallation"]["publicId"]

    Repo.insert!(%CMS.Model.CommunityLifecycle{community_id: ctx.community.id, state: :archived},
      conflict_target: :community_id,
      on_conflict: [set: [state: :archived]]
    )

    assert {:error, :widget_unavailable} =
             CMS.resolve_widget_installation(id, "https://docs.example.org")
  end

  test "rejects invalid origins and callers without this community's Lord membership", ctx do
    for origins <- [
          [],
          ["https://*.example.org"],
          ["https://user@example.org"],
          ["http://example.org"],
          ["https://example.org/path"],
          ["https://example.org?query"],
          Enum.map(1..11, &"https://host#{&1}.example.org")
        ] do
      assert %{"errors" => [_]} = browser(ctx, @save, %{"origins" => origins, "enabled" => true})
    end

    assert %{"data" => %{"widgetInstallation" => nil}} = browser(ctx, @settings)
    {:ok, outsider} = db_insert(:user)
    {:ok, session} = BrowserSessions.create(outsider)
    assert %{"errors" => [_]} = browser(%{ctx | session: session}, @settings)

    assert %{"errors" => [_]} =
             browser(%{ctx | session: session}, @save, %{
               "origins" => ["https://example.org"],
               "enabled" => true
             })
  end

  defp browser(ctx, document, variables \\ %{}) do
    build_conn()
    |> put_req_cookie("groupher-auth.token", ctx.session.access_token)
    |> put_req_header("origin", "https://groupher.localhost")
    |> put_req_header("content-type", "application/json")
    |> put_req_header("x-groupher-csrf", "1")
    |> post("/graphql", %{
      query: document,
      variables: Map.put(variables, "community", ctx.community.slug)
    })
    |> json_response(200)
  end
end
