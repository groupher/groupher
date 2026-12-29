defmodule GroupherServer.Analysis.Contribution.Query do
  @moduledoc """
  Reads user and community contribution facts and rebuilds cacheable digests.

      contribution facts -> Query -> digest / cache
  """

  import Ecto.Query, warn: false
  import Helper.Utils

  alias GroupherServer.Accounts

  alias GroupherServer.{Analysis, CMS, Repo}
  alias Analysis.Contribution.Model.{CommunityContribute, UserContribute}
  alias CMS.Model.Community
  alias Accounts.Model.User
  alias Helper.{Cache, Datetime, QueryBuilder}

  @community_contribute_days Analysis.Contribution.Config.community_contribute_days()
  @user_contribute_months Analysis.Contribution.Config.user_contribute_months()

  @doc """
  Returns the contribution digest for a user.

  ## Examples

      Analysis.Contribution.Query.list_contributions_digest(user)
  """
  @spec list_contributions_digest(User.t()) :: {:ok, map()}
  def list_contributions_digest(%User{id: id}) do
    today = Datetime.today()

    UserContribute
    |> where([c], c.user_id == ^id)
    |> where([c], c.date <= ^today)
    |> QueryBuilder.recent_inserted([months: @user_contribute_months], today)
    |> select([c], %{date: c.date, count: c.count})
    |> Repo.all()
    |> to_user_digest(today)
    |> done()
  end

  @spec list_contributions_digest(Community.t()) :: {:ok, list()} | {:error, term()}
  def list_contributions_digest(%Community{id: id}) do
    scope = Cache.scope(:community_contributes, id)

    case Cache.get(:common, scope) do
      {:ok, result} -> {:ok, result}
      {:error, _} -> contributes_then_cache(%Community{id: id})
    end
  end

  @doc """
  Rebuilds and caches the community contribution digest.

  ## Examples

      Analysis.Contribution.Query.contributes_then_cache(community)
  """
  @spec contributes_then_cache(Community.t()) :: {:ok, list()} | {:error, term()}
  def contributes_then_cache(%Community{id: id}) do
    scope = Cache.scope(:community_contributes, id)

    today = Datetime.today()

    %Community{id: id}
    |> community_records(today)
    |> to_counts_digest(today)
    |> done_and_cache(:common, scope, expire_min: 10)
  end

  @doc """
  Returns recent community contribution facts for workflow projection updates.

  ## Examples

      Analysis.Contribution.Query.community_records(community)
  """
  @spec community_records(Community.t()) :: list()
  def community_records(%Community{} = community) do
    community_records(community, Datetime.today())
  end

  defp community_records(%Community{id: id}, today) do
    CommunityContribute
    |> where([c], c.community_id == ^id)
    |> QueryBuilder.recent_inserted([days: @community_contribute_days], today)
    |> select([c], %{date: c.date, count: c.count})
    |> Repo.all()
  end

  @doc """
  Converts community contribution facts into the fixed dashboard digest shape.

  ## Examples

      Analysis.Contribution.Query.digest_from_records(records)
  """
  @spec digest_from_records(list()) :: list()
  def digest_from_records(records) do
    to_counts_digest(records, Datetime.today())
  end

  defp to_user_digest(data, end_date) do
    start_date = Datetime.shift(end_date, months: -@user_contribute_months)
    total_count = Enum.reduce(data, 0, &(&1.count + &2))
    %{start_date: start_date, end_date: end_date, total_count: total_count, records: data}
  end

  defp to_counts_digest(record, today) do
    case length(record) == @community_contribute_days + 1 do
      true ->
        record
        |> Enum.sort_by(&Datetime.to_date(&1.date), Date)
        |> Enum.map(& &1.count)

      false ->
        count = @community_contribute_days
        return_count = count + 1
        empty_tuple = return_count |> repeat(0) |> List.to_tuple()

        Enum.reduce(record, empty_tuple, fn record, acc ->
          diff = Date.diff(Datetime.to_date(record.date), today)
          put_elem(acc, diff + count, record.count)
        end)
        |> Tuple.to_list()
    end
  end
end
