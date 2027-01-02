# 无后台生产者的正式只读核验；写权变更仍由mix search.ownership执行。
alias GroupherServer.{CMS, EventHub, Repo, Search}
alias Search.Model.{ExternalAttempt, IndexState, WriterState}
:dev = Mix.env()
config = Application.fetch_env!(:groupher_server, :search_writer_target)
"isolated" = config.account
"isolated" = config.environment
"artiments" = config.index

platform = Application.fetch_env!(:groupher_server, :search_artiments)[:platform]
GroupherServer.CMS.SearchArtiments.Disabled = platform

{:ok, {:ok, proof}, _} =
  Ecto.Migrator.with_repo(Repo, fn _ ->
    EventHub.install_registry!()
    state = Repo.get_by!(WriterState, logical_index: "artiments")
    index = Repo.get_by!(IndexState, index_name: "artiments")

    proof =
      if System.get_env("CI_BROWSER_OWNERSHIP_CHECK") == "empty" do
        :legacy = state.mode
        1 = state.generation

        counts = %{
          communities: Repo.aggregate(CMS.Model.Community, :count),
          outbox: Repo.aggregate(CMS.Outbox.Event, :count),
          externalAttempts: Repo.aggregate(ExternalAttempt, :count)
        }

        %{communities: 0, outbox: 0, externalAttempts: 0} = counts
        %{counts: counts, mode: state.mode, generation: state.generation}
      else
        2 = config.generation
        :owned = state.mode
        2 = state.generation
        :ready = index.state
        {:ok, target} = Search.IndexOwnership.target(config)
        ^target = Map.take(state, [:index_name, :task_namespace])
        {:ok, version} = Search.IndexOwnership.owned_index_version()
        {:ok, pending} = Search.IndexOwnership.drain_status()

        negative =
          Enum.map(
            [
              Map.put(config, :generation, 3),
              Map.put(config, :index, config.index <> "-negative")
            ],
            fn invalid ->
              try do
                Application.put_env(:groupher_server, :search_writer_target, invalid)
                {:error, reason} = Search.IndexOwnership.owned_index_version()

                %{
                  dimension:
                    if(invalid.generation != config.generation, do: "generation", else: "index"),
                  result: reason
                }
              after
                Application.put_env(:groupher_server, :search_writer_target, config)
              end
            end
          )

        {:ok, ^version} = Search.IndexOwnership.owned_index_version()

        %{
          mode: state.mode,
          generation: state.generation,
          target: target,
          queryVersion: version,
          pending: pending,
          rejectedInvalidTargets: negative
        }
      end

    {:ok,
     Map.merge(proof, %{
       database: Repo.config()[:database],
       adapter: inspect(platform)
     })}
  end)

IO.puts(Jason.encode!(proof))
