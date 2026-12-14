defmodule GroupherServer.Test.Mutation.CMS.CommandReceiptRetry do
  @moduledoc false

  use GroupherServer.TestMate

  import Ecto.Query

  alias GroupherServer.{CMS, Observer}
  alias CMS.Model.CommandReceipt

  @shadow_query S.Dsb.m(:update_dashboard_content_shadow)
  @save_theme_query S.Dsb.m(:save_custom_theme_preset)
  @select_theme_query S.Dsb.m(:select_theme_preset)

  @pagi_query """
  mutation($community: String!, $mode: PagiMode!, $mobileMode: PagiMode!, $expectedRevision: Int!, $commandId: ID!) {
    updateDashboardPagiMode(community: $community, mode: $mode, mobileMode: $mobileMode, expectedRevision: $expectedRevision, commandId: $commandId) {
      pagiMode pagiMobileMode pagiRevision
    }
  }
  """

  setup do
    {:ok, user} = db_insert(:user)
    {:ok, community} = mock_community(user)
    {:ok, ~m(community user)a}
  end

  describe "dashboard section receipts" do
    test "same command id and params recover the first confirmation without a second write",
         ~m(community)a do
      conn = dashboard_conn()
      command_id = Ecto.UUID.generate()

      assert %{"contentShadow" => true} = call_shadow(conn, community, true, command_id)

      receipt = receipt!(command_id)
      assert receipt.confirmation["operation"] == "dashboard.update_section"
      assert receipt.confirmation["data"]["section"] == "content_shadow"
      assert receipt.confirmation["data"]["value"] == true
      assert is_binary(receipt.confirmation["data"]["value_digest"])

      assert {%{"contentShadow" => true}, 0} =
               count_writes(fn -> call_shadow(conn, community, true, command_id) end)

      assert receipt!(command_id).confirmation == receipt.confirmation
      assert dashboard_value(community) == true

      events =
        Repo.all(from(e in Observer.Diagnostics.Model.Event, where: e.command_id == ^command_id))

      assert length(events) == 2
      assert Enum.sort(Enum.map(events, & &1.outcome)) == ["committed", "recovered"]
      assert Enum.uniq(Enum.map(events, & &1.operation_ref)) == [receipt.operation_ref]
      assert length(Enum.uniq(Enum.map(events, & &1.http_request_id))) == 2
    end

    test "a stale tab cannot save or create a receipt under the new browser account",
         ~m(community user)a do
      {:ok, other} = db_insert(:user)
      command_id = Ecto.UUID.generate()

      # Both users can update the same Dashboard.
      first = dashboard_browser_conn(user)
      second = dashboard_browser_conn(other)

      assert %{"contentShadow" => false} =
               call_shadow(second, community, false, Ecto.UUID.generate())

      from_stale_tab = put_req_header(second, "x-groupher-expected-account", "user:#{user.login}")

      response =
        from_stale_tab
        |> post("/graphiql",
          query: @shadow_query,
          variables: shadow_vars(community, true, command_id)
        )
        |> json_response(409)

      assert graphql_error_code(response) == "command_account_mismatch"
      assert dashboard_value(community) == false
      assert receipts(command_id) == []

      first = put_req_header(first, "x-groupher-expected-account", "user:#{user.login}")
      assert %{"contentShadow" => true} = call_shadow(first, community, true, command_id)
      assert %{"contentShadow" => true} = call_shadow(first, community, true, command_id)
      assert [_] = receipts(command_id)
    end

    test "same command id with different params is a conflict", ~m(community)a do
      conn = dashboard_conn()
      command_id = Ecto.UUID.generate()

      assert %{"contentShadow" => true} = call_shadow(conn, community, true, command_id)

      response = raw_call(conn, @shadow_query, shadow_vars(community, false, command_id))

      assert graphql_error_code(response) == 4530
      assert dashboard_value(community) == true
      assert length(receipts(command_id)) == 1
    end

    test "a late retry of A recovers A while the dashboard keeps B", ~m(community)a do
      conn = dashboard_conn()
      a_id = Ecto.UUID.generate()
      b_id = Ecto.UUID.generate()

      assert %{"contentShadow" => true} = call_shadow(conn, community, true, a_id)
      assert %{"contentShadow" => false} = call_shadow(conn, community, false, b_id)

      assert {%{"contentShadow" => false}, 0} =
               count_writes(fn -> call_shadow(conn, community, true, a_id) end)

      assert receipt!(a_id).confirmation["data"]["value"] == true
      assert dashboard_value(community) == false
    end

    test "pagi mode idempotency keeps the first expected revision", ~m(community)a do
      conn = dashboard_conn()
      command_id = Ecto.UUID.generate()

      assert %{"pagiRevision" => 1} =
               call_pagi(conn, community, "PAGE", "LOAD_MORE", 0, command_id)

      assert {%{"pagiRevision" => 1}, 0} =
               count_writes(fn ->
                 call_pagi(conn, community, "PAGE", "LOAD_MORE", 0, command_id)
               end)

      response =
        raw_call(conn, @pagi_query, pagi_vars(community, "PAGE", "LOAD_MORE", 1, command_id))

      assert graphql_error_code(response) == 4530
      assert dashboard_revision(community) == 1
    end

    test "an expired result window returns command_result_expired", ~m(community)a do
      conn = dashboard_conn()
      command_id = Ecto.UUID.generate()

      assert %{"contentShadow" => true} = call_shadow(conn, community, true, command_id)

      # Identity (30d) stays valid; only the 24h result window lapses. The same
      # params can no longer be recovered, so the retry must reconcile instead.
      CommandReceipt
      |> where(command_id: ^command_id)
      |> Repo.update_all(set: [expires_at: DateTime.add(DateTime.utc_now(), -60, :second)])

      response = raw_call(conn, @shadow_query, shadow_vars(community, true, command_id))

      assert graphql_error_code(response) == 4536
      assert dashboard_value(community) == true
    end

    test "recovery after read access is revoked returns permission_denied",
         ~m(community user)a do
      command_id = Ecto.UUID.generate()

      assert {:ok, _dashboard} =
               CMS.Dashboard.update(community, :content_shadow, true, user, command_id)

      assert receipt!(command_id).confirmation["data"]["value"] == true

      # The community is no longer publicly readable. The recovered command
      # must surface the read denial instead of returning the Dashboard; the
      # receipt stays recoverable so the caller can reconcile it later.
      {:ok, _lifecycle} =
        CMS.Communities.Lifecycle.transition(community.slug, :suspended,
          audit_action: "community.lifecycle_reconciled"
        )

      assert {:error, error} =
               CMS.Dashboard.update(community, :content_shadow, true, user, command_id)

      assert error.code == 4616
      assert dashboard_value(community) == true
      assert receipt!(command_id).confirmation["data"]["value"] == true
    end
  end

  describe "theme preset receipts" do
    test "omitted theme base uses the stored base on replay", ~m(community user)a do
      initial = %{theme_preset: :custom, theme_preset_base: :claude, theme_overwrite: %{}}

      assert {:ok, _} =
               CMS.Dashboard.save_custom_theme_preset(
                 community,
                 initial,
                 user,
                 Ecto.UUID.generate()
               )

      args = Map.delete(initial, :theme_preset_base)
      command_id = Ecto.UUID.generate()

      assert {:ok, first} =
               CMS.Dashboard.save_custom_theme_preset(community, args, user, command_id)

      assert {{:ok, replay}, 0} =
               count_writes(fn ->
                 CMS.Dashboard.save_custom_theme_preset(community, args, user, command_id)
               end)

      assert first.layout.custom_theme_preset == replay.layout.custom_theme_preset
      assert receipt!(command_id).confirmation["data"]["preset"] == "claude"
    end

    test "an omitted theme overwrite and an explicit empty overwrite share the identity",
         ~m(community)a do
      conn = theme_conn(community)
      command_id = Ecto.UUID.generate()

      assert %{"layout" => %{"themePreset" => "CUSTOM"}} =
               gq_mutation(conn, @save_theme_query, %{
                 community: community.slug,
                 commandId: command_id,
                 themePreset: "CUSTOM",
                 themePresetBase: "CLAUDE"
               })

      # Omitting `themeOverwrite` and sending `{}` are the same business input;
      # the retry must recover the receipt instead of reporting a conflict.
      assert {%{"layout" => %{"themePreset" => "CUSTOM"}}, 0} =
               count_writes(fn ->
                 gq_mutation(conn, @save_theme_query, %{
                   community: community.slug,
                   commandId: command_id,
                   themePreset: "CUSTOM",
                   themePresetBase: "CLAUDE",
                   themeOverwrite: "{}"
                 })
               end)
    end

    test "same command id recovers a saved palette without a second write",
         ~m(community)a do
      conn = theme_conn(community)
      command_id = Ecto.UUID.generate()

      variables = %{
        community: community.slug,
        commandId: command_id,
        themePreset: "CUSTOM",
        themePresetBase: "CLAUDE",
        themeOverwrite: theme_overwrite("#112233")
      }

      assert %{"layout" => %{"themePreset" => "CUSTOM"}} =
               gq_mutation(conn, @save_theme_query, variables)

      receipt = receipt!(command_id)
      assert receipt.confirmation["operation"] == "dashboard.save_custom_theme_preset"
      assert receipt.confirmation["data"]["preset"] == "claude"
      assert is_binary(receipt.confirmation["data"]["config_digest"])

      assert {%{"layout" => %{"themePreset" => "CUSTOM"}}, 0} =
               count_writes(fn -> gq_mutation(conn, @save_theme_query, variables) end)

      assert receipt!(command_id).confirmation == receipt.confirmation
      assert custom_palette(community) == "#112233"
    end

    test "same command id with a different palette is a conflict", ~m(community)a do
      conn = theme_conn(community)
      command_id = Ecto.UUID.generate()

      variables = %{
        community: community.slug,
        commandId: command_id,
        themePreset: "CUSTOM",
        themePresetBase: "CLAUDE",
        themeOverwrite: theme_overwrite("#112233")
      }

      assert %{"layout" => %{"themePreset" => "CUSTOM"}} =
               gq_mutation(conn, @save_theme_query, variables)

      response =
        raw_call(
          conn,
          @save_theme_query,
          Map.put(variables, :themeOverwrite, theme_overwrite("#445566"))
        )

      assert graphql_error_code(response) == 4530
      assert custom_palette(community) == "#112233"
      assert length(receipts(command_id)) == 1
    end

    test "same command id recovers a selected preset without a second write",
         ~m(community)a do
      conn = theme_conn(community)
      command_id = Ecto.UUID.generate()

      variables = %{
        community: community.slug,
        commandId: command_id,
        themePreset: "CLAUDE"
      }

      assert %{"layout" => %{"themePreset" => "CLAUDE"}} =
               gq_mutation(conn, @select_theme_query, variables)

      receipt = receipt!(command_id)
      assert receipt.confirmation["operation"] == "dashboard.select_theme_preset"
      assert receipt.confirmation["data"]["preset"] == "claude"

      assert {%{"layout" => %{"themePreset" => "CLAUDE"}}, 0} =
               count_writes(fn -> gq_mutation(conn, @select_theme_query, variables) end)

      assert receipt!(command_id).confirmation == receipt.confirmation
      assert dashboard_layout(community).theme_preset == :claude
    end

    test "same command id with a different selected preset is a conflict",
         ~m(community)a do
      conn = theme_conn(community)
      command_id = Ecto.UUID.generate()

      variables = %{
        community: community.slug,
        commandId: command_id,
        themePreset: "CLAUDE"
      }

      assert %{"layout" => %{"themePreset" => "CLAUDE"}} =
               gq_mutation(conn, @select_theme_query, variables)

      response =
        raw_call(conn, @select_theme_query, Map.put(variables, :themePreset, "SOLARIZED"))

      assert graphql_error_code(response) == 4530
      assert dashboard_layout(community).theme_preset == :claude
      assert length(receipts(command_id)) == 1
    end

    test "retrying an earlier theme save does not revert a later selection",
         ~m(community)a do
      conn = theme_conn(community)
      save_id = Ecto.UUID.generate()
      select_id = Ecto.UUID.generate()

      save_variables = %{
        community: community.slug,
        commandId: save_id,
        themePreset: "CUSTOM",
        themePresetBase: "CLAUDE",
        themeOverwrite: theme_overwrite("#112233")
      }

      select_variables = %{
        community: community.slug,
        commandId: select_id,
        themePreset: "CLAUDE"
      }

      assert %{"layout" => %{"themePreset" => "CUSTOM"}} =
               gq_mutation(conn, @save_theme_query, save_variables)

      assert %{"layout" => %{"themePreset" => "CLAUDE"}} =
               gq_mutation(conn, @select_theme_query, select_variables)

      # The save also activates the custom preset, so a late recovery of it must
      # not switch the active theme back; the current Dashboard wins.
      assert {%{"layout" => %{"themePreset" => "CLAUDE"}}, 0} =
               count_writes(fn -> gq_mutation(conn, @save_theme_query, save_variables) end)

      assert receipt!(save_id).confirmation["data"]["preset"] == "claude"
      assert dashboard_layout(community).theme_preset == :claude
      assert custom_palette(community) == "#112233"
    end
  end

  describe "tag reindex receipts" do
    setup ~m(community user)a do
      {:ok, resources} =
        CMS.Communities.create_tag_group(
          community,
          :post,
          %{title: "Resources"},
          user,
          Ecto.UUID.generate()
        )

      {:ok, general} =
        CMS.Communities.create_tag_group(
          community,
          :post,
          %{title: "General"},
          user,
          Ecto.UUID.generate()
        )

      attrs = Map.merge(mock_attrs(:community_tag), %{group_id: resources.id})

      {:ok, tag1} =
        CMS.Communities.create_tag(community, :post, attrs, user, Ecto.UUID.generate())

      {:ok, tag2} =
        CMS.Communities.create_tag(
          community,
          :post,
          unique_community_tag_attrs(attrs, "2"),
          user,
          Ecto.UUID.generate()
        )

      attrs2 = Map.merge(mock_attrs(:community_tag), %{group_id: general.id})

      {:ok, tag3} =
        CMS.Communities.create_tag(
          community,
          :post,
          unique_community_tag_attrs(attrs2, "3"),
          user,
          Ecto.UUID.generate()
        )

      {:ok, ~m(resources general tag1 tag2 tag3)a}
    end

    test "array order does not change the tag reindex identity",
         ~m(community resources general tag1 tag2 tag3)a do
      conn = tags_conn(community)
      command_id = Ecto.UUID.generate()

      tags = [
        %{id: tag1.id, groupId: resources.id, index: 0},
        %{id: tag2.id, groupId: general.id, index: 1},
        %{id: tag3.id, groupId: resources.id, index: 1}
      ]

      assert %{"done" => true} = call_reindex(conn, community, tags, command_id)

      assert {%{"done" => true}, 0} =
               count_writes(fn ->
                 call_reindex(conn, community, Enum.reverse(tags), command_id)
               end)

      assert receipt!(command_id).confirmation["data"]["thread"] == "post"
      assert receipt!(command_id).confirmation["data"]["count"] == 3
      assert is_binary(receipt!(command_id).confirmation["data"]["order_digest"])
    end

    test "moving the same tags to another group is a conflict",
         ~m(community resources general tag1 tag2)a do
      conn = tags_conn(community)
      command_id = Ecto.UUID.generate()

      tags = [
        %{id: tag1.id, groupId: resources.id, index: 0},
        %{id: tag2.id, groupId: resources.id, index: 1}
      ]

      assert %{"done" => true} = call_reindex(conn, community, tags, command_id)

      # Same flattened tag order, different group assignment: the claim identity
      # covers (tag_id, group_id, index), so this cannot recover the receipt.
      moved = [
        %{id: tag1.id, groupId: general.id, index: 0},
        %{id: tag2.id, groupId: general.id, index: 1}
      ]

      response = raw_call(conn, tags_query(), tags_vars(community, moved, command_id))

      assert graphql_error_code(response) == 4530
      assert tag_position(tag1.id) == {resources.id, 0}
      assert tag_position(tag2.id) == {resources.id, 1}
    end

    test "changing a tag index with the same command id is a conflict",
         ~m(community resources general tag1 tag2 tag3)a do
      conn = tags_conn(community)
      command_id = Ecto.UUID.generate()

      tags = [
        %{id: tag1.id, groupId: resources.id, index: 0},
        %{id: tag2.id, groupId: resources.id, index: 1},
        %{id: tag3.id, groupId: general.id, index: 0}
      ]

      assert %{"done" => true} = call_reindex(conn, community, tags, command_id)

      swapped =
        Enum.map(tags, fn
          %{id: id} when id == tag1.id -> %{id: tag1.id, groupId: resources.id, index: 1}
          %{id: id} when id == tag2.id -> %{id: tag2.id, groupId: resources.id, index: 0}
          tag -> tag
        end)

      response =
        raw_call(conn, tags_query(), tags_vars(community, swapped, command_id))

      assert graphql_error_code(response) == 4530
      assert tag_position(tag1.id) == {resources.id, 0}
      assert tag_position(tag2.id) == {resources.id, 1}
    end
  end

  defp dashboard_browser_conn(user) do
    # Stamp the same Passport as the other Dashboard write tests, then use the real cookie.
    _ =
      simu_conn(:user, user,
        passport: %{
          global: %{is_root: false, permissions: %{"community.update" => true}},
          communities: %{},
          community_permissions: %{}
        }
      )

    {:ok, session} = Accounts.Profiles.BrowserSessions.create(user)

    simu_conn(:guest)
    |> Plug.Test.put_req_cookie("groupher-auth.token", session.access_token)
    |> put_req_header("x-groupher-csrf", "1")
    |> put_req_header("origin", "https://dash.groupher.com")
    |> put_req_header("content-type", "application/json")
  end

  defp dashboard_conn do
    simu_conn(:user,
      passport: %{
        global: %{is_root: false, permissions: %{"community.update" => true}},
        communities: %{},
        community_permissions: %{}
      }
    )
  end

  defp theme_conn(community) do
    simu_conn(:user,
      passport: %{
        global: %{is_root: false, permissions: %{"community.update" => true}},
        communities: %{community.slug => %{permissions: %{"dashboard.theme.update" => true}}},
        community_permissions: %{}
      }
    )
  end

  defp tags_conn(community) do
    simu_conn(:user,
      passport: %{
        global: %{is_root: false, permissions: %{}},
        communities: %{community.title => %{permissions: %{"community_tag.reindex" => true}}},
        community_permissions: %{}
      }
    )
  end

  defp call_shadow(conn, community, enabled, command_id) do
    gq_mutation(conn, @shadow_query, shadow_vars(community, enabled, command_id))
  end

  defp shadow_vars(community, enabled, command_id) do
    %{community: community.slug, enabled: enabled, commandId: command_id}
  end

  defp call_pagi(conn, community, mode, mobile_mode, revision, command_id) do
    gq_mutation(conn, @pagi_query, pagi_vars(community, mode, mobile_mode, revision, command_id))
  end

  defp pagi_vars(community, mode, mobile_mode, revision, command_id) do
    %{
      community: community.slug,
      mode: mode,
      mobileMode: mobile_mode,
      expectedRevision: revision,
      commandId: command_id
    }
  end

  defp call_reindex(conn, community, tags, command_id) do
    gq_mutation(conn, tags_query(), tags_vars(community, tags, command_id))
  end

  defp tags_vars(community, tags, command_id) do
    %{community: community.slug, thread: "POST", tags: tags, commandId: command_id}
  end

  defp tags_query, do: S.CommunityTag.m(:reindex_community_tags)

  defp raw_call(conn, query, variables) do
    conn
    |> post("/graphiql", query: query, variables: variables)
    |> json_response(200)
  end

  defp graphql_error_code(%{"errors" => [%{"extensions" => %{"code" => code}} | _]}), do: code

  defp graphql_error_code(response) do
    flunk("expected a GraphQL error, got: #{inspect(response)}")
  end

  defp receipt!(command_id) do
    [receipt] = receipts(command_id)
    receipt
  end

  defp receipts(command_id) do
    CommandReceipt
    |> where(command_id: ^command_id)
    |> Repo.all()
  end

  defp dashboard_value(community) do
    {:ok, dashboard} = CMS.Dashboard.Persist.dashboard(community)
    dashboard.content_shadow
  end

  defp dashboard_layout(community) do
    {:ok, dashboard} = CMS.Dashboard.Persist.dashboard(community)
    dashboard.layout
  end

  defp custom_palette(community) do
    get_in(dashboard_layout(community).custom_theme_preset, ["overwrite", "light", "primaryColor"])
  end

  defp theme_overwrite(primary_color) do
    Jason.encode!(%{"light" => %{"primaryColor" => primary_color}})
  end

  defp dashboard_revision(community) do
    {:ok, dashboard} = CMS.Dashboard.Persist.dashboard(community)
    dashboard.pagi_revision
  end

  defp tag_position(tag_id) do
    {:ok, tag} = ORM.find(CMS.Model.CommunityTag, tag_id)
    {tag.group_id, tag.index}
  end

  defp count_writes(fun) do
    Process.put(:command_receipt_updates, 0)
    handler_id = "command-receipt-write-probe-#{System.unique_integer([:positive])}"

    :telemetry.attach(
      handler_id,
      [:groupher_server, :repo, :query],
      &__MODULE__.count_update/4,
      nil
    )

    try do
      {fun.(), Process.get(:command_receipt_updates, 0)}
    after
      :telemetry.detach(handler_id)
      Process.delete(:command_receipt_updates)
    end
  end

  def count_update(_event, _measurements, %{query: query}, _config) when is_binary(query) do
    if String.starts_with?(String.trim_leading(query), "UPDATE") do
      Process.put(:command_receipt_updates, Process.get(:command_receipt_updates, 0) + 1)
    end
  end

  def count_update(_event, _measurements, _metadata, _config), do: :ok
end
