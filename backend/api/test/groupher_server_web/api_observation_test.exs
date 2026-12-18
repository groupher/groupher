defmodule GroupherServerWeb.ApiObservationTest do
  use GroupherServer.TestMate, async: false
  import Plug.Conn
  alias GroupherServer.{Accounts, Monitor, Test}
  alias Accounts.Profiles.BrowserSessions
  alias Monitor.API.Model.Request
  alias Monitor.Access.Model.Event
  alias GroupherServerWeb.GraphQL.ApiObservation
  alias Test.MonitorApiPlug

  @create """
  mutation($expires: DateTime!, $grants: [CredentialGrantInput!]!) {
    createCredential(mode: API, name: "monitor-contract", expiresAt: $expires, grants: $grants) { token }
  }
  """
  setup do
    saved =
      Map.new(
        [:community_api_enabled, :api_token_origin_secret],
        &{&1, Application.fetch_env(:groupher_server, &1)}
      )

    Application.put_env(:groupher_server, :community_api_enabled, true)
    Application.put_env(:groupher_server, :api_token_origin_secret, :local)

    on_exit(fn ->
      for {key, value} <- saved do
        case value do
          {:ok, original} -> Application.put_env(:groupher_server, key, original)
          :error -> Application.delete_env(:groupher_server, key)
        end
      end
    end)

    {:ok, owner} = db_insert(:user)
    {:ok, community} = mock_community(owner)
    {:ok, other} = mock_community(owner)
    {:ok, session} = BrowserSessions.create(owner)

    browser =
      build_conn()
      |> put_req_cookie("groupher-auth.token", session.access_token)
      |> put_req_header("content-type", "application/json")
      |> put_req_header("x-groupher-csrf", "1")
      |> put_req_header("origin", "https://dash.groupher.localhost")

    %{"token" => token} =
      gq_query(browser, @create, %{
        expires: DateTime.add(DateTime.utc_now(), 3600) |> DateTime.to_iso8601(),
        grants:
          Enum.map(
            [community, other],
            &%{community: &1.slug, permissions: Jason.encode!(%{"analysis.web.read" => true})}
          )
      })

    {:ok, token: token, community: community, other: other}
  end

  test "HTTP 200 部分失败保留真实单社区、多根操作和三条决定", %{token: token, community: community} do
    response =
      request(
        token,
        "query($c:String!){a:first(community:$c) b:second(community:$c,mood:\"fail\") c:third(community:$c)}",
        %{c: community.slug}
      )

    assert %{"data" => %{"a" => "accepted", "b" => nil, "c" => "accepted"}, "errors" => [_]} =
             Jason.decode!(response.resp_body)

    [id] = get_resp_header(response, "x-request-id")
    row = Repo.get_by!(Request, request_id: id)
    assert row.status == 200
    assert row.community_id == community.id
    assert row.execution_status == "partial_failed"
    assert row.execution_error_count == 1
    assert row.execution_error_classes == ["application"]
    assert row.root_field_count == 3
    assert row.operation_type == "mixed"
    assert row.access_complete
    assert %DateTime{} = row.completed_at

    assert Repo.aggregate(
             from(e in Event, where: e.request_id == ^id and e.stage == "field_authorization"),
             :count
           ) == 3

    refute inspect(row) =~ "private-marker"
    assert Process.get({ApiObservation, id}) == nil
  end

  test "别名、重复 fragment 和跳过字段按实际投影去重", %{token: token, community: community, other: other} do
    response =
      request(
        token,
        """
        query($c:String!,$other:String!,$skip:Boolean!){...Chosen ...Chosen foreign:first(community:$other) @skip(if:$skip)}
        fragment Chosen on RootQueryType {same:first(community:$c)}
        """,
        %{c: community.slug, other: other.slug, skip: true}
      )

    [id] = get_resp_header(response, "x-request-id")

    assert %{
             community_id: community_id,
             root_field_count: 1,
             operation_type: "query.first",
             execution_status: "succeeded",
             access_complete: true
           } = Repo.get_by!(Request, request_id: id)

    assert community_id == community.id
  end

  test "全部执行失败仍有单社区归属；混合社区不能按成功字段推断", %{token: token, community: community, other: other} do
    failed =
      request(token, "query($c:String!){first(community:$c,mood:\"fail\")}", %{c: community.slug})

    [failed_id] = get_resp_header(failed, "x-request-id")

    assert %{community_id: cid, execution_status: "failed"} =
             Repo.get_by!(Request, request_id: failed_id)

    assert cid == community.id

    mixed =
      request(
        token,
        "query($c:String!,$o:String!){a:first(community:$c) b:first(community:$o,mood:\"fail\")}",
        %{c: community.slug, o: other.slug}
      )

    [mixed_id] = get_resp_header(mixed, "x-request-id")

    assert %{
             community_id: nil,
             execution_status: "partial_failed",
             root_field_count: 2,
             operation_type: "query.first"
           } = Repo.get_by!(Request, request_id: mixed_id)
  end

  test "GraphQL 验证失败与无效凭据均不伪造执行成功", %{token: token} do
    validation = request(token, "{doesNotExist}")
    [id] = get_resp_header(validation, "x-request-id")

    assert %{execution_status: "not_executed", community_id: nil, status: 200} =
             Repo.get_by!(Request, request_id: id)

    rejected = request("grp_" <> String.duplicate("x", 43), "{first(community:\"home\")}")
    [denied_id] = get_resp_header(rejected, "x-request-id")
    assert rejected.status == 401

    assert %{credential_id: nil, execution_status: "not_executed", community_id: nil} =
             Repo.get_by!(Request, request_id: denied_id)

    assert %{stage: "credential_authentication", result: "deny"} =
             Repo.get_by!(Event, request_id: denied_id)
  end

  test "真实错误响应回调补齐 500，崩溃前的允许决定仍保留", %{token: token, community: community} do
    assert_error_sent(500, fn ->
      request(token, "query($c:String!){first(community:$c,mood:\"raise\")}", %{c: community.slug})
    end)

    row =
      Repo.one!(
        from(r in Request,
          where:
            not is_nil(r.credential_id) and r.status == 500 and r.community_id == ^community.id
        )
      )

    assert row.execution_status == "unknown"
    assert row.execution_error_classes == ["internal"]
    assert %DateTime{} = row.completed_at

    assert %{result: "allow", stage: "field_authorization"} =
             Repo.get_by!(Event, request_id: row.request_id)

    assert Process.get({ApiObservation, row.request_id}) == nil
  end

  test "90 成功和 10 执行失败均独立确认归属，不能变成 0/90", %{token: token, community: community} do
    ids =
      for number <- 1..100 do
        mood = if number <= 10, do: "fail", else: "ok"

        response =
          request(token, "query($c:String!,$m:String!){first(community:$c,mood:$m)}", %{
            c: community.slug,
            m: mood
          })

        assert response.status == 200
        [id] = get_resp_header(response, "x-request-id")
        id
      end

    own = from(r in Request, where: r.request_id in ^ids and r.community_id == ^community.id)
    assert Repo.aggregate(own, :count) == 100
    assert Repo.aggregate(from(r in own, where: r.execution_status == "failed"), :count) == 10
    assert Repo.aggregate(from(r in own, where: r.execution_status == "succeeded"), :count) == 90
    assert Repo.aggregate(from(r in own, where: is_nil(r.completed_at)), :count) == 0
  end

  test "完成采集故障保留业务响应和预留用量，独立信号仍可见", %{token: token, community: community} do
    Application.put_env(
      :groupher_server,
      :api_request_repo,
      GroupherServer.Test.FailingApiCompletionRepo
    )

    on_exit(fn -> Application.delete_env(:groupher_server, :api_request_repo) end)
    response = request(token, "query($c:String!){first(community:$c)}", %{c: community.slug})
    assert response.status == 200
    assert %{"data" => %{"first" => "accepted"}} = Jason.decode!(response.resp_body)
    [id] = get_resp_header(response, "x-request-id")

    assert %{status: nil, completed_at: nil, credential_id: credential} =
             Repo.get_by!(Request, request_id: id)

    assert is_integer(credential)
    :sys.get_state(Monitor.Collection)

    assert {:ok, %{failures: %{api_request_not_recorded: 1}}} =
             Monitor.Collection.snapshot(:api, {:community, community.id})
  end

  test "预留故障拒绝执行，record 不得绕过必需计量", %{token: token, community: community} do
    Application.put_env(
      :groupher_server,
      :api_request_repo,
      GroupherServer.Test.FailingApiReservationRepo
    )

    on_exit(fn -> Application.delete_env(:groupher_server, :api_request_repo) end)
    response = request(token, "query($c:String!){first(community:$c)}", %{c: community.slug})
    assert response.status == 503
    [id] = get_resp_header(response, "x-request-id")
    refute Repo.get_by(Request, request_id: id)

    assert %{stage: "operation_admission", reason: "usage_unavailable", result: "deny"} =
             Repo.get_by!(Event, request_id: id)
  end

  test "准入审计故障不丢失独立归属，但覆盖完整性必须为 false", %{token: token, community: community} do
    Application.put_env(
      :groupher_server,
      :credential_access_event_repo,
      GroupherServer.Test.FailingAccessRepo
    )

    on_exit(fn -> Application.delete_env(:groupher_server, :credential_access_event_repo) end)
    response = request(token, "query($c:String!){first(community:$c)}", %{c: community.slug})
    [id] = get_resp_header(response, "x-request-id")

    assert %{community_id: cid, access_complete: false, execution_status: "succeeded"} =
             Repo.get_by!(Request, request_id: id)

    assert cid == community.id
    refute Repo.get_by(Event, request_id: id)
    :sys.get_state(Monitor.Collection)

    assert {:ok, %{failures: %{access_write_failed: 1}}} =
             Monitor.Collection.snapshot(:access, {:community, cid}, :api)
  end

  test "超时经真实错误回调完成，未假装 GraphQL 成功", %{token: token, community: community} do
    assert_error_sent(500, fn ->
      request(token, "query($c:String!){first(community:$c,mood:\"timeout\")}", %{
        c: community.slug
      })
    end)

    row =
      Repo.one!(from(r in Request, where: r.community_id == ^community.id and r.status == 500))

    assert row.execution_status == "unknown"
    assert %DateTime{} = row.completed_at
    assert Process.get({ApiObservation, row.request_id}) == nil
  end

  test "900 次凭据拒绝不会改变根字段 95 允许、5 拒绝", %{token: token, community: community} do
    {:ok, credential} = Accounts.verify_api_credential(token)
    grant = Enum.find(credential.grants, &(&1.community_id == community.id))

    ids =
      for number <- 1..100 do
        permissions = if number <= 5, do: %{}, else: %{"analysis.web.read" => true}

        Repo.update_all(from(g in Accounts.Model.CredentialGrant, where: g.id == ^grant.id),
          set: [permissions: permissions]
        )

        response = request(token, "query($c:String!){first(community:$c)}", %{c: community.slug})
        [id] = get_resp_header(response, "x-request-id")
        id
      end

    denied_ids =
      for _ <- 1..900 do
        response = request("grp_" <> String.duplicate("x", 43), "{first(community:\"home\")}")
        assert response.status == 401
        [id] = get_resp_header(response, "x-request-id")
        id
      end

    field = from(e in Event, where: e.request_id in ^ids and e.stage == "field_authorization")
    assert Repo.aggregate(field, :count) == 100
    assert Repo.aggregate(from(e in field, where: e.result == "allow"), :count) == 95
    assert Repo.aggregate(from(e in field, where: e.result == "deny"), :count) == 5

    assert Repo.aggregate(
             from(e in Event,
               where:
                 e.request_id in ^denied_ids and e.stage == "credential_authentication" and
                   is_nil(e.community_id)
             ),
             :count
           ) == 900
  end

  test "连接已关闭时不将响应生成状态当作客户端收到，重复错误回调保留首次结果", %{token: token, community: community} do
    conn =
      Plug.Test.conn(
        :post,
        "/graphql",
        Jason.encode!(%{
          query: "query($c:String!){first(community:$c)}",
          variables: %{c: community.slug}
        })
      )
      |> put_req_header("content-type", "application/json")
      |> put_req_header("authorization", "Bearer #{token}")

    {_, payload} = conn.adapter
    conn = %{conn | adapter: {GroupherServer.Test.MonitorClosedAdapter, payload}}

    assert_raise MatchError, fn -> MonitorApiPlug.call(conn, MonitorApiPlug.init([])) end

    row = Repo.one!(from(r in Request, where: r.community_id == ^community.id))
    assert row.status == 200
    assert row.execution_status == "succeeded"
    assert %DateTime{} = row.completed_at
    assert Process.get({ApiObservation, row.request_id}) == nil
  end

  defp request(token, query, variables \\ %{}) do
    Plug.Test.conn(:post, "/graphql", Jason.encode!(%{query: query, variables: variables}))
    |> put_req_header("content-type", "application/json")
    |> put_req_header("authorization", "Bearer #{token}")
    |> MonitorApiPlug.call(MonitorApiPlug.init([]))
  end
end
