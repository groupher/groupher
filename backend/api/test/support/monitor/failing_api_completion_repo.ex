defmodule GroupherServer.Test.FailingApiCompletionRepo do
  @moduledoc false
  defdelegate insert_all(schema, entries, options), to: GroupherServer.Repo
  defdelegate one(query, options), to: GroupherServer.Repo

  def update_all(query, [set: [community_id: _]] = update, options) do
    GroupherServer.Repo.update_all(query, update, options)
  end

  def update_all(_, _, _) do
    raise DBConnection.ConnectionError, message: "controlled completion failure"
  end
end
