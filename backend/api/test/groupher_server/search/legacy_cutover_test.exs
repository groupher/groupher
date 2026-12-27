defmodule GroupherServer.Search.LegacyCutoverTest do
  @moduledoc "只在本测试的隔离平台验证旧作业排空和迟到写入。"
  use GroupherServer.TestMate, async: false

  import Ecto.Query
  alias GroupherServer.{CMS, EventHub, Repo, Search}
  alias CMS.SearchArtiments.{Indexer, SourceEvents}
  alias CMS.Model.BindingInstance
  alias CMS.Outbox.Event
  alias CMS.Interactions.Model.ConsumerProgress
  alias CMS.SearchArtiments.Model.DeletionDelivery
  alias Search.Model.Document

  defmodule Platform do
    @moduledoc false
    alias GroupherServer.CMS
    @behaviour CMS.SearchArtiments.PlatformAdapter

    def child_spec(_) do
      %{
        id: __MODULE__,
        start: {Agent, :start_link, [fn -> %{sealed: false, writes: []} end, [name: __MODULE__]]}
      }
    end

    def seal, do: Agent.update(__MODULE__, &%{&1 | sealed: true})
    def writes, do: Agent.get(__MODULE__, & &1.writes)

    @impl true
    def upsert(rows, _opts), do: write(:upsert, Enum.map(rows, & &1.ref))
    @impl true
    def delete(refs), do: write(:delete, refs)
    @impl true
    def update_metrics(rows), do: write(:metrics, Enum.map(rows, &elem(&1, 0)))
    @impl true
    def search(_), do: {:error, :disabled}

    defp write(action, targets) do
      Agent.get_and_update(__MODULE__, fn
        %{sealed: true} = state -> {{:error, :legacy_write_closed}, state}
        state -> {{:ok, :pass}, %{state | writes: [{action, targets} | state.writes]}}
      end)
    end
  end

  setup do
    start_supervised!(Platform)
    config = Application.fetch_env!(:groupher_server, :search_artiments)
    previous = Application.get_env(:groupher_server, :search_source_joint)

    Application.put_env(
      :groupher_server,
      :search_artiments,
      Keyword.put(config, :platform, Platform)
    )

    Application.put_env(:groupher_server, :search_source_joint, true)

    on_exit(fn ->
      Application.put_env(:groupher_server, :search_artiments, config)

      if is_nil(previous) do
        Application.delete_env(:groupher_server, :search_source_joint)
      else
        Application.put_env(:groupher_server, :search_source_joint, previous)
      end
    end)

    %{registry: SourceEvents.registry!()}
  end

  test "冻结旧写权前完成原范围工作，迟到作业拒绝，唯一投影交付", %{registry: registry} do
    {site, article, _, _} = mock_article(:post)
    root = Repo.get_by!(Event, resource_id: article.id, event: "article.published")

    assert {:ok, :pass} =
             CMS.Outbox.Workflow.Article.perform(%Oban.Job{
               args: %{"event_id" => root.id},
               attempt: 1,
               max_attempts: 3
             })

    old =
      Repo.all(
        from(e in Event, where: e.resource_id == ^article.id and e.event == "article.search_sync")
      )

    assert old != []
    assert {:error, :legacy_pending} = drained(article.id)

    for event <- old do
      job = %Oban.Job{args: %{"event_id" => event.id}, attempt: 1, max_attempts: 3}
      assert {:ok, :pass} = CMS.Outbox.Workflow.Article.perform(job)
    end

    assert {:ok, :pass} = drained(article.id)
    assert [{:upsert, [_]} | _] = Platform.writes()
    Platform.seal()
    writes = Platform.writes()
    assert {:error, :legacy_write_closed} = Indexer.upsert_article(:post, article.id)
    assert {:error, :legacy_write_closed} = Indexer.sync_binding(:post, article.id, site.id)
    assert {:error, :legacy_write_closed} = Indexer.delete_article(:post, article.id)
    assert {:error, :legacy_write_closed} = CMS.SearchArtiments.update_metrics_confirmed([])
    assert {:error, :legacy_write_closed} = CMS.SearchArtiments.delete_confirmed([])
    assert writes == Platform.writes()
    assert %BindingInstance{id: scope} = Repo.get_by!(BindingInstance, article_id: article.id)

    event =
      Repo.one!(
        from(e in EventHub.Model.Event,
          where: e.type == "post_search_source" and e.payload["article_id"] == ^article.id
        )
      )

    assert {:ok, _} = EventHub.handoff(registry, event.id, %{})

    assert {:ok, [%{status: :completed}]} =
             EventHub.consume(registry, :isolated_post_search, 0, 1)

    assert %{state: :active, scope_ref: ^scope} = Repo.get_by!(Document, article_id: article.id)
    assert writes == Platform.writes()
  end

  defp drained(id) do
    outbox =
      from(e in Event,
        where:
          e.resource_id == ^id and
            e.event in [
              "article.search_sync",
              "article.published",
              "article.updated",
              "article.visibility_changed",
              "article.review_changed"
            ] and e.status != :done
      )

    progress =
      from(p in ConsumerProgress,
        where:
          p.consumer == "search" and p.target_ref == ^id and
            (p.status in [:failed, :claimed] or p.applied < p.requested)
      )

    deletions =
      from(d in DeletionDelivery, where: d.resource_identity == ^id and d.state != :confirmed)

    jobs =
      from(j in Oban.Job,
        where:
          j.worker == "GroupherServer.Jobs.SearchIndex" and j.args["ref"] == ^id and
            j.state not in ["completed", "cancelled"]
      )

    if Enum.any?([outbox, progress, deletions, jobs], &Repo.exists?/1) do
      {:error, :legacy_pending}
    else
      {:ok, :pass}
    end
  end
end
