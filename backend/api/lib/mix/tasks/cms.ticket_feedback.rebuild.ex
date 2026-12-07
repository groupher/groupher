defmodule Mix.Tasks.Cms.TicketFeedback.Rebuild do
  @shortdoc "Checks or repairs the public Ticket feedback projection for one community"
  @moduledoc """
  mix cms.ticket_feedback.rebuild --community home [--dry-run] [--batch-size 100] [--after UUID]

      Operator checkpoint -> current facts -> repair report
  """
  use Mix.Task
  alias GroupherServer.{CMS, Repo}

  @impl Mix.Task
  def run(argv) do
    {opts, rest} =
      OptionParser.parse!(argv,
        strict: [community: :string, batch_size: :integer, after: :string, dry_run: :boolean]
      )

    if rest != [] || !opts[:community], do: Mix.raise("Expected --community SLUG")
    Mix.Task.run("app.config")
    {:ok, result, _apps} = Ecto.Migrator.with_repo(Repo, fn _ -> rebuild(opts) end, pool_size: 2)

    case result do
      {:ok, report} -> Mix.shell().info(Jason.encode!(report))
      {:error, reason} -> Mix.raise("Rebuild failed: #{inspect(reason)}")
    end
  end

  defp rebuild(opts) do
    community = Repo.get_by!(CMS.Model.Community, slug: opts[:community])
    emit = &Mix.shell().info(Jason.encode!(&1))

    CMS.Tickets.FeedbackRebuild.run(community, opts, emit)
  end
end
