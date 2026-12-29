defmodule InteractionA0.Diagnostics.TestSupport do
  @moduledoc "详细诊断的真实GraphQL请求及独立夹具；不接入业务运行路径。"
  import ExUnit.Assertions
  import Phoenix.ConnTest
  import Plug.Conn
  import GroupherServer.Support.Factory
  import GroupherServer.Test.ConnSimulator
  alias GroupherServer.Repo
  alias GroupherServer.CMS.Model.ArticleBinding
  alias InteractionA0.Diagnostics.Capture
  @endpoint InteractionA0.Diagnostics.Endpoint

  def fixture do
    owner = user()
    actor = user()
    {:ok, community} = mock_community(owner)
    {_, article, _, _} = mock_article(:post, community, owner)
    binding = Repo.get_by!(ArticleBinding, article_id: article.id, community_id: community.id)
    {:ok, _} = InteractionA0.PriorState.template(article, actor)

    documents =
      Map.new(["UpvotePost", "UndoUpvotePost"], fn op ->
        {op, File.read!(Path.join(System.fetch_env!("SCENARIO_GRAPHQL_DIR"), op <> ".graphql"))}
      end)

    %{
      owner: owner,
      actor: actor,
      community: community,
      article: article,
      documents: documents,
      path: %{community: community.slug, thread: "POST", innerId: to_string(binding.inner_id)}
    }
  end

  def user do
    key = Ecto.UUID.generate() |> String.replace("-", "")

    {:ok, user} =
      db_insert(
        :user,
        mock_attrs(
          :user,
          %{login: "d12" <> String.slice(key, 0, 15), email: key <> "@example.test"}
        )
      )

    user
  end

  def prebuild(f), do: Map.put(f, :prepared_conn, simu_conn(:user, f.actor))

  def request(f, variant, operation, opts \\ []) do
    id = opts[:command_id] || Ecto.UUID.generate()
    request_id = Ecto.UUID.generate()
    op = if operation == :add, do: "UpvotePost", else: "UndoUpvotePost"
    request_started = System.monotonic_time()
    before_info = process_info()
    Capture.mark("request_enter/#{request_id}")

    run = fn ->
      Capture.mark("checkout_callback_enter/#{request_id}")
      conn = f[:prepared_conn] || simu_conn(:user, f.actor)
      Capture.mark("client_connection_prepared/#{request_id}")

      response =
        conn
        |> put_private(:a0_group, opts[:group] || :g1)
        |> put_private(:d12_variant, variant)
        |> put_req_header("x-request-id", request_id)
        |> post("/graphql", %{
          query: Map.fetch!(f.documents, op),
          operationName: op,
          variables: %{article: f.path, commandId: id}
        })

      Capture.mark("endpoint_returned/#{request_id}")
      body = json_response(response, 200)
      Capture.mark("response_decoded/#{request_id}")
      body
    end

    Capture.mark("checkout_requested/#{request_id}")
    body = if Keyword.get(opts, :outer, true), do: Repo.checkout(run), else: run.()
    Capture.mark("checkout_returned/#{request_id}")
    Capture.mark("request_leave/#{request_id}")

    {body,
     %{
       request_id: request_id,
       command_id: id,
       actor_id: f.actor.id,
       article_id: f.article.id,
       operation: operation,
       started_native: request_started,
       elapsed_us:
         System.convert_time_unit(
           System.monotonic_time() - request_started,
           :native,
           :microsecond
         ),
       process_before: before_info,
       process_after: process_info()
     }}
  end

  defp process_info do
    Process.info(self(), [:reductions, :memory, :garbage_collection])
    |> Enum.map(fn
      {:garbage_collection, values} -> {:garbage_collection, Map.new(values)}
      other -> other
    end)
    |> Map.new()
  end

  def ok({body, _}, operation), do: ok(body, operation)

  def ok(body, operation) do
    assert body["errors"] in [nil, []], inspect(body["errors"])
    body["data"][if(operation == :add, do: "upvotePost", else: "undoUpvotePost")]
  end
end
