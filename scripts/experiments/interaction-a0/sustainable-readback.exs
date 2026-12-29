import Ecto.Query
alias GroupherServer.Repo
alias GroupherServer.CMS.Model.{ArticleUpvote, CommandReceipt}
alias GroupherServer.CMS.Model.Interaction.RoaringBitmap, as: Bitmap
require Bitmap

unless Mix.env() == :test and
         Repo.config()[:database] == "groupher_groupher_d6af7f10_d6af7f107ce11860_test" do
  raise "only the owned A0 test database is allowed"
end

report_path = System.fetch_env!("A0_SUSTAINABLE_REPORT")
report = report_path |> File.read!() |> Jason.decode!()
first = report["trace"] |> File.stream!() |> Enum.take(1) |> hd() |> Jason.decode!()

Ecto.Adapters.SQL.Sandbox.unboxed_run(Repo, fn ->
  target =
    Repo.one!(
      from(r in CommandReceipt,
        join: e in "a0_boundary_events",
        on: e.operation_ref == r.operation_ref,
        where: r.command_id == ^first["command_id"],
        select: type(e.article_id, Ecto.UUID)
      )
    )

  facts =
    Repo.all(
      from(f in ArticleUpvote,
        join: s in "a0_boundary_stats",
        on: s.article_id == f.article_id,
        where: f.article_id == ^target,
        select: %{user_id: f.user_id, present_in_bitmap: Bitmap.contains(s.user_ids, f.user_id)}
      )
    )

  saved =
    Repo.one!(
      from(s in "a0_boundary_stats",
        where: s.article_id == type(^target, Ecto.UUID),
        select: %{
          count: s.count,
          cardinality: fragment("rb64_cardinality(?)", s.user_ids),
          revision: s.revision
        }
      )
    )

  unless Enum.all?(facts, & &1.present_in_bitmap) and saved.count == length(facts) and
           saved.cardinality == length(facts) do
    raise "sustainable final bitmap differs from the complete current Fact set"
  end

  File.write!(
    report_path <> ".readback.json",
    Jason.encode!(%{
      target: target,
      facts: facts,
      stats: saved,
      exact_set_match: true,
      scope:
        "after the input and autonomous drain; every live Fact is in Bitmap and equal cardinality excludes extras"
    }) <> "\n"
  )

  IO.puts("Exact Fact/Bitmap set matched: #{length(facts)}")
end)
