defmodule GroupherServerWeb.McpObserverTest do
  use GroupherServer.TestMate, async: false

  import Ecto.Query
  import Plug.Conn

  alias GroupherServer.{Jobs, Observer, Passport, Repo}
  alias Jobs.McpCallRetention
  alias Observer.Mcp.Model.{Call, Feedback}
  alias Passport.Model.GlobalPassport
  alias GroupherServerWeb.{Schema, ServiceAuth.Verifier}

  @ingest_path "/internal/observer/mcp-calls"
  @feedback_path "/internal/observer/mcp-feedbacks"
  @page """
  query Traces($filter: McpCallFilter, $after: String) {
    pagedMcpCalls(first: 1, after: $after, filter: $filter) {
      entries { callId login communitySlug requestId summary { days dimension } }
      latestReceivedAt
      windowStart windowEnd visibleUntil
      hasNextPage endCursor
    }
  }
  """
  @detail """
  query Trace($callId: ID!, $filter: McpCallFilter) {
    mcpCall(callId: $callId, filter: $filter) { callId result }
  }
  """

  setup do
    key = JOSE.JWK.generate_key({:rsa, 2048})
    kid = Ecto.UUID.generate()
    {_, public_key} = key |> JOSE.JWK.to_public() |> JOSE.JWK.to_map()
    previous = Application.get_env(:groupher_server, Verifier)

    Application.put_env(:groupher_server, Verifier,
      issuer: "https://auth.test",
      jwks: %{"keys" => [Map.put(public_key, "kid", kid)]}
    )

    on_exit(fn -> Application.put_env(:groupher_server, Verifier, previous) end)
    {:ok, signer: {key, kid}}
  end

  test "requires the dedicated service identity and makes duplicate delivery idempotent", %{
    signer: signer
  } do
    attrs = call_attrs()
    assert post_call(nil, attrs).status == 401

    for overrides <- [
          %{"aud" => "phoenix:mcp-graphql"},
          %{"scope" => "mcp:query"},
          %{"sub" => "service:auth"},
          %{"mcp_delegation" => %{"credential_id" => 1}}
        ] do
      assert post_call(token(signer, overrides), attrs).status == 401
    end

    signed = token(signer, %{})

    assert query_profile(:insert, ["INSERT observer.mcp_calls"], fn ->
             post_call(signed, attrs)
           end).status == 204

    assert query_profile(:duplicate, ["INSERT observer.mcp_calls"], fn ->
             post_call(signed, Map.put(attrs, "duration_ms", 99))
           end).status == 204

    assert Repo.get!(Call, attrs["call_id"]).duration_ms == attrs["duration_ms"]

    invalid =
      load_call("community_analysis_pages")
      |> Map.put("summary", %{"days" => 7, "received" => "some free-form personal information"})

    assert post_call(signed, invalid).status == 422
    refute Repo.get(Call, invalid["call_id"])
  end

  test "platform Traces use the same window for pages and details and require current global grant" do
    {:ok, reader} = db_insert(:user)
    {:ok, community_admin} = db_insert(:user)
    {:ok, _} = mock_community(community_admin)

    permission =
      Repo.insert!(%GlobalPassport{
        user_id: reader.id,
        permissions: %{"mcp.insights.read" => true}
      })

    first = call_attrs()
    second = %{first | "call_id" => Ecto.UUID.generate(), "duration_ms" => 2}
    assert {:ok, :pass} = Observer.mcp_call_record(first)
    assert {:ok, :pass} = Observer.mcp_call_record(second)
    context = %{cur_user: reader}
    filter = %{"requestId" => first["request_id"]}
    read = fn variables -> Absinthe.run(@page, Schema, context: context, variables: variables) end

    assert {:ok, %{data: %{"pagedMcpCalls" => first_page}}} =
             query_profile(
               :page,
               [
                 "SELECT passport.global_passports",
                 "SELECT observer.mcp_calls",
                 "SELECT observer.mcp_calls"
               ],
               fn -> read.(%{"filter" => filter}) end
             )

    assert [%{"callId" => first_id, "summary" => %{"days" => 7, "dimension" => "PATH"}}] =
             first_page["entries"]

    assert first_page["hasNextPage"]
    assert is_binary(first_page["latestReceivedAt"])

    assert {:ok, %{data: %{"pagedMcpCalls" => empty_page}}} =
             read.(%{
               "filter" => %{
                 "requestId" => Ecto.UUID.generate(),
                 "visibleUntil" => first_page["visibleUntil"]
               }
             })

    assert empty_page["entries"] == []
    assert empty_page["latestReceivedAt"] == first_page["latestReceivedAt"]

    # A late arrival has the same occurrence time but falls beyond the first page's visibility cutoff.
    third = %{first | "call_id" => Ecto.UUID.generate()}
    assert {:ok, :pass} = Observer.mcp_call_record(third)

    assert {:ok, %{data: %{"pagedMcpCalls" => next_page}}} =
             read.(%{"filter" => filter, "after" => first_page["endCursor"]})

    assert [%{"callId" => second_id}] = next_page["entries"]
    assert Enum.sort([first_id, second_id]) == Enum.sort([first["call_id"], second["call_id"]])
    assert next_page["windowStart"] == first_page["windowStart"]
    assert next_page["windowEnd"] == first_page["windowEnd"]
    assert next_page["visibleUntil"] == first_page["visibleUntil"]
    refute next_page["hasNextPage"]

    assert {:ok, %{data: %{"mcpCall" => nil}}} =
             query_profile(
               :detail,
               ["SELECT passport.global_passports", "SELECT observer.mcp_calls"],
               fn ->
                 Absinthe.run(@detail, Schema,
                   context: context,
                   variables: %{
                     "callId" => third["call_id"],
                     "filter" => Map.put(filter, "visibleUntil", first_page["visibleUntil"])
                   }
                 )
               end
             )

    assert {:ok, %{errors: [_ | _]}} =
             Absinthe.run(@page, Schema, context: %{cur_user: community_admin})

    Repo.delete!(permission)

    assert {:ok, %{errors: [_ | _]}} =
             Absinthe.run(@detail, Schema, context: context, variables: %{"callId" => first_id})
  end

  test "retention removes only expired fixture rows" do
    expired = call_attrs() |> Map.put("occurred_at", DateTime.add(DateTime.utc_now(), -31, :day))
    fresh = call_attrs()

    for attrs <- [expired, fresh], do: assert({:ok, :pass} = Observer.mcp_call_record(attrs))

    assert {:ok, :pass} =
             query_profile(:retention, ["DELETE observer.mcp_calls"], fn ->
               McpCallRetention.perform(%Oban.Job{})
             end)

    assert [fresh["call_id"]] ==
             Repo.all(
               from(call in Call,
                 where: call.call_id in ^[expired["call_id"], fresh["call_id"]],
                 select: call.call_id
               )
             )
  end

  test "feedback requires the recorded consent, waits for ingestion, and limits distinct submissions",
       %{signer: signer} do
    signed = token(signer, %{})
    subject = String.duplicate("a", 64)
    call = call_attrs() |> Map.merge(%{"intent" => "compare", "feedback_subject" => subject})

    payload = %{
      "call_id" => call["call_id"],
      "feedback_subject" => subject,
      "category" => "missing_capability"
    }

    assert post_call(nil, payload, @feedback_path).status == 401
    assert post_call(signed, payload, @feedback_path).status == 409
    assert post_call(signed, call).status == 204

    assert post_call(
             signed,
             %{payload | "feedback_subject" => String.duplicate("f", 64)},
             @feedback_path
           ).status == 404

    assert post_call(signed, payload, @feedback_path).status == 201
    assert post_call(signed, payload, @feedback_path).status == 200

    for index <- 2..11 do
      id = Ecto.UUID.generate()
      assert post_call(signed, %{call | "call_id" => id}).status == 204

      assert post_call(signed, %{payload | "call_id" => id}, @feedback_path).status ==
               if(index == 11, do: 429, else: 201)
    end

    assert post_call(signed, payload, @feedback_path).status == 200

    expired = %{
      call
      | "call_id" => Ecto.UUID.generate(),
        "occurred_at" => DateTime.add(DateTime.utc_now(), -25, :hour)
    }

    assert post_call(signed, expired).status == 204

    assert post_call(signed, %{payload | "call_id" => expired["call_id"]}, @feedback_path).status ==
             404

    unsigned = %{call | "call_id" => Ecto.UUID.generate(), "feedback_subject" => nil}
    assert post_call(signed, unsigned).status == 204

    {:ok, reader} = db_insert(:user)

    Repo.insert!(%GlobalPassport{user_id: reader.id, permissions: %{"mcp.insights.read" => true}})

    query = """
    {
      mcpInsightsOverview(filter: {intent: "compare"}) {
        total succeeded failed distinctUsers p95DurationMs tools { tool total }
      }
      pagedMcpFeedback(filter: {intent: "compare"}, first: 1) {
        eligibleCalls feedbackCalls
        entries { tool category }
        endCursor
        hasNextPage
      }
    }
    """

    assert {:ok, %{errors: [_ | _]}} = Absinthe.run(query, Schema)

    assert {:ok, %{data: %{"mcpInsightsOverview" => overview, "pagedMcpFeedback" => page}}} =
             Absinthe.run(query, Schema, context: %{cur_user: reader})

    assert %{"total" => 13, "succeeded" => 13, "p95DurationMs" => 1.0} = overview

    assert [%{"tool" => "community_analysis_pages", "category" => "missing_capability"}] =
             page["entries"]

    assert %{"eligibleCalls" => 12, "feedbackCalls" => 10} = page
    assert page["hasNextPage"]
    assert is_binary(page["endCursor"])

    assert {:ok, next} =
             query_profile(
               "feedback page",
               [
                 "SELECT passport.global_passports",
                 "SELECT observer.mcp_calls",
                 "SELECT observer.mcp_calls"
               ],
               fn ->
                 GroupherServer.Observer.mcp_feedback_page(
                   GroupherServer.Auth.Actor.from_context(%{cur_user: reader}),
                   %{intent: "compare"},
                   %{first: 1, after: page["endCursor"]}
                 )
               end
             )

    assert %{eligible_calls: 12, feedback_calls: 10, entries: [_]} = next

    overview =
      "query Window($filter: McpCallFilter) { mcpInsightsOverview(filter: $filter) { windowStart windowEnd visibleUntil } }"

    feedback =
      "query Page($filter: McpCallFilter, $after: String) { pagedMcpFeedback(filter: $filter, first: 1, after: $after) { entries { callId } windowStart } }"

    filter = %{
      "intent" => "compare",
      "windowStart" => DateTime.to_iso8601(next.window_start),
      "windowEnd" => DateTime.to_iso8601(next.window_end),
      "visibleUntil" => DateTime.to_iso8601(next.visible_until)
    }

    assert {:ok, %{data: %{"mcpInsightsOverview" => bounds}}} =
             Absinthe.run(overview, Schema,
               context: %{cur_user: reader},
               variables: %{"filter" => filter}
             )

    assert bounds == Map.delete(filter, "intent")

    assert {:ok, %{data: %{"pagedMcpFeedback" => %{"entries" => [_], "windowStart" => start}}}} =
             Absinthe.run(feedback, Schema,
               context: %{cur_user: reader},
               variables: %{
                 "filter" => Map.put(bounds, "intent", "compare"),
                 "after" => page["endCursor"]
               }
             )

    assert start == bounds["windowStart"]

    assert {:ok, %{data: %{"pagedMcpCalls" => traces}}} =
             Absinthe.run(@page, Schema,
               context: %{cur_user: reader},
               variables: %{"filter" => filter}
             )

    assert {:ok, %{data: %{"pagedMcpCalls" => %{"entries" => [_], "windowStart" => ^start}}}} =
             Absinthe.run(@page, Schema,
               context: %{cur_user: reader},
               variables: %{
                 "filter" => Map.put(bounds, "intent", "compare"),
                 "after" => traces["endCursor"]
               }
             )

    actor = GroupherServer.Auth.Actor.from_context(%{cur_user: reader})

    assert {:ok, %{window_start: from, window_end: to}} =
             Observer.mcp_calls_page(actor, %{window_days: 7}, %{})

    assert DateTime.diff(to, from, :second) == 7 * 86_400

    assert {:error, :invalid_mcp_call_filter} =
             Observer.mcp_calls_page(actor, %{window_days: 31}, %{})

    assert %Feedback{inserted_at: %{microsecond: {_, 6}}} =
             Repo.get_by!(Feedback, call_id: call["call_id"])

    boundary = DateTime.add(DateTime.utc_now(:second), -1, :second)
    later = %{boundary | microsecond: {800_000, 6}}
    cutoff = %{boundary | microsecond: {200_000, 6}}
    earlier = DateTime.add(boundary, -1, :second)

    Repo.update_all(from(row in Call, where: row.intent == "compare"),
      set: [occurred_at: earlier, inserted_at: earlier]
    )

    Repo.update_all(
      from(row in Feedback,
        where:
          row.call_id in subquery(
            from(c in Call, where: c.intent == "compare", select: c.call_id)
          )
      ),
      set: [inserted_at: later]
    )

    assert {:ok, %{eligible_calls: 12, feedback_calls: 0, entries: []}} =
             Observer.mcp_feedback_page(actor, %{intent: "compare", visible_until: cutoff}, %{})

    assert {:ok, %{eligible_calls: 12, feedback_calls: 10}} =
             Observer.mcp_feedback_page(actor, %{intent: "compare", visible_until: later}, %{})
  end

  defp post_call(token, attrs, path \\ @ingest_path) do
    conn = build_conn() |> put_req_header("content-type", "application/json")
    conn = if token, do: put_req_header(conn, "authorization", "Bearer " <> token), else: conn
    post(conn, path, Jason.encode!(attrs))
  end

  defp query_profile(label, expected, fun) do
    id = make_ref()
    event = Repo.config()[:telemetry_prefix] ++ [:query]
    :ok = :telemetry.attach(id, event, &__MODULE__.capture_mcp_sql/4, {self(), id})

    try do
      {total, result} = :timer.tc(fun)
      samples = query_samples(id, [])
      assert Enum.map(samples, &elem(&1, 0)) == expected

      if System.get_env("MCP_OBSERVER_SQL_EVIDENCE") == "1" do
        IO.puts("MCP_OBSERVER_SQL #{label} total_us=#{total} queries=#{inspect(samples)}")
      end

      result
    after
      :telemetry.detach(id)
    end
  end

  @doc false
  def capture_mcp_sql(_, measures, %{query: statement}, {owner, id}) when self() == owner do
    case Regex.run(
           ~r/^(SELECT|INSERT|DELETE) .*?"(observer|passport)"\."(mcp_calls|global_passports)"/,
           statement
         ) do
      [_, verb, schema, name] ->
        duration = System.convert_time_unit(measures.query_time, :native, :microsecond)
        send(owner, {id, {verb <> " " <> schema <> "." <> name, duration}})

      _ ->
        :ok
    end
  end

  def capture_mcp_sql(_, _, _, _), do: :ok

  defp query_samples(id, acc) do
    receive do
      {^id, sample} -> query_samples(id, [sample | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  defp call_attrs, do: load_call("community_analysis_pages")

  defp load_call(tool) do
    %{
      "call_id" => Ecto.UUID.generate(),
      "request_id" => Ecto.UUID.generate(),
      "tool" => tool,
      "occurred_at" => DateTime.add(DateTime.utc_now(), -30, :second),
      "duration_ms" => 1,
      "result" => "success",
      "transport" => "http",
      "summary" => %{"days" => 7, "dimension" => "PATH"}
    }
  end

  defp token({key, kid}, overrides) do
    now = DateTime.to_unix(DateTime.utc_now())

    claims =
      Map.merge(
        %{
          "iss" => "https://auth.test",
          "aud" => "phoenix:mcp-observer",
          "sub" => "service:mcp",
          "scope" => "mcp:observe",
          "jti" => Ecto.UUID.generate(),
          "iat" => now,
          "nbf" => now,
          "exp" => now + 30
        },
        overrides
      )

    {_, token} =
      key
      |> JOSE.JWT.sign(%{"alg" => "RS256", "typ" => "service_access+jwt", "kid" => kid}, claims)
      |> JOSE.JWS.compact()

    token
  end
end
