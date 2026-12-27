defmodule GroupherServer.PublicCache.CloudflareRateLimitTest do
  @moduledoc false

  use GroupherServer.DataCase, async: false

  alias GroupherServer.{CMS, Jobs, PublicCache, Repo}
  alias CMS.Outbox.Event
  alias Jobs.CMSOutboxComment
  alias Jobs.PublicCachePurge
  alias PublicCache.{Cloudflare, Model.Invalidation}

  setup do
    previous = Application.get_env(:groupher_server, Cloudflare)

    Application.put_env(:groupher_server, Cloudflare,
      zone_id: "test-zone",
      api_token: "test-token",
      req_options: [plug: {Req.Test, __MODULE__}]
    )

    on_exit(fn ->
      if previous == nil do
        Application.delete_env(:groupher_server, Cloudflare)
      else
        Application.put_env(:groupher_server, Cloudflare, previous)
      end
    end)

    :ok
  end

  test "preserves Cloudflare Retry-After and snoozes the durable invalidation" do
    Req.Test.expect(__MODULE__, fn conn ->
      conn
      |> Plug.Conn.put_resp_header("retry-after", "17")
      |> Plug.Conn.put_resp_header("content-type", "application/json")
      |> Plug.Conn.resp(429, ~s({"success":false}))
    end)

    assert {:error, {:cloudflare_rate_limited, seconds}} =
             Cloudflare.purge(["community[home]"])

    assert seconds in 18..21

    assert {:ok, invalidation} =
             PublicCache.invalidate_now(
               :community_presentation_changed,
               %{community: "home"},
               causation_id: Ecto.UUID.generate()
             )

    job = %Oban.Job{
      id: 1,
      args: %{"invalidation_id" => invalidation.id},
      attempt: 1,
      max_attempts: 8
    }

    Req.Test.expect(__MODULE__, fn conn ->
      conn
      |> Plug.Conn.put_resp_header("retry-after", "17")
      |> Plug.Conn.put_resp_header("content-type", "application/json")
      |> Plug.Conn.resp(429, ~s({"success":false}))
    end)

    before = DateTime.utc_now(:second)
    assert {:snooze, seconds} = PublicCachePurge.perform(job)
    after_perform = DateTime.utc_now(:second)
    assert seconds in 18..21

    assert %Invalidation{
             status: :pending,
             attempts: 1,
             locked_at: nil,
             locked_by: nil,
             last_error_code: "cloudflare_rate_limited",
             updated_at: updated_at,
             available_at: available_at
           } = Repo.get!(Invalidation, invalidation.id)

    assert DateTime.compare(updated_at, before) != :lt
    assert DateTime.compare(updated_at, after_perform) != :gt
    assert DateTime.diff(available_at, updated_at, :second) == seconds
    Req.Test.verify!(__MODULE__)
  end

  test "snoozes CMS comment effects after a Cloudflare rate limit" do
    Req.Test.expect(__MODULE__, fn conn ->
      conn
      |> Plug.Conn.put_resp_header("retry-after", "9")
      |> Plug.Conn.put_resp_header("content-type", "application/json")
      |> Plug.Conn.resp(429, ~s({"success":false}))
    end)

    assert {:ok, event} =
             enqueue_outbox(%{
               event: "comment.changed",
               worker: CMSOutboxComment,
               resource_type: "comment",
               resource_id: "429-test",
               operation_ref: Ecto.UUID.generate(),
               dedupe_key: CMS.Outbox.DedupeKey.encode(["429-test", "comment.changed"]),
               data: %{
                 article_id: Ecto.UUID.generate(),
                 community: "home",
                 community_id: 1,
                 thread: "post",
                 inner_id: 42,
                 comments_revision: 1,
                 count_changed: false
               }
             })

    before = DateTime.utc_now(:second)

    assert {:snooze, seconds} =
             CMSOutboxComment.perform(%Oban.Job{
               id: 2,
               args: %{"event_id" => event.id},
               attempt: 1,
               max_attempts: 8
             })

    after_perform = DateTime.utc_now(:second)
    assert seconds in 10..11

    assert %Event{
             status: :retrying,
             attempts: 1,
             last_error_code: "cloudflare_rate_limited",
             locked_at: nil,
             locked_by: nil,
             updated_at: updated_at,
             available_at: available_at
           } = Repo.get!(Event, event.id)

    assert DateTime.compare(updated_at, before) != :lt
    assert DateTime.compare(updated_at, after_perform) != :gt
    assert DateTime.diff(available_at, updated_at, :second) == seconds
    Req.Test.verify!(__MODULE__)
  end

  test "accepts the HTTP-date form of Retry-After" do
    retry_at = DateTime.utc_now() |> DateTime.add(30, :second)
    header = Calendar.strftime(retry_at, "%a, %d %b %Y %H:%M:%S GMT")

    Req.Test.expect(__MODULE__, fn conn ->
      conn
      |> Plug.Conn.put_resp_header("retry-after", header)
      |> Plug.Conn.put_resp_header("content-type", "application/json")
      |> Plug.Conn.resp(429, ~s({"success":false}))
    end)

    assert {:error, {:cloudflare_rate_limited, seconds}} = Cloudflare.purge(["community[home]"])
    assert seconds in 25..35
    Req.Test.verify!(__MODULE__)
  end

  defp enqueue_outbox(attrs) do
    case Repo.transaction(fn -> CMS.Outbox.send(attrs) end) do
      {:ok, result} -> result
      {:error, reason} -> {:error, reason}
    end
  end
end
